package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/yobrosoft/sift/backend/internal/api"
	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/config"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	slog.SetDefault(logger)

	if err := run(logger); err != nil {
		logger.Error("server exited", "error", err)
		os.Exit(1)
	}
}

func run(logger *slog.Logger) error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	st, err := openStore(ctx, cfg, logger)
	if err != nil {
		return err
	}
	defer func() {
		if cerr := st.Close(); cerr != nil {
			logger.Error("close store", "error", cerr)
		}
	}()

	var appleVerifier *auth.AppleVerifier
	if cfg.JWTSigningKey != "" {
		appleVerifier = auth.NewAppleVerifier(auth.AppleVerifierOptions{
			Audience: cfg.AppleAudience,
		})
	}

	srv := api.NewServer(api.Options{
		Store: st,
		Auth: auth.Middleware{
			APIKey:        cfg.APIKey,
			CuratorAPIKey: cfg.CuratorAPIKey,
			ProbeAPIKey:   cfg.ProbeAPIKey,
			UserID:        cfg.UserID,
			JWTSigningKey: cfg.JWTSigningKey,
		},
		AppleVerifier:        appleVerifier,
		AppleUsers:           cfg.AppleUserMap,
		AppleAutoProvision:   cfg.AppleAutoProvision,
		AppleAutoClaimUserID: cfg.AppleAutoClaimUserID,
		JWTSigningKey:        cfg.JWTSigningKey,
		Webhook: webhook.Client{
			URL:    cfg.WebhookURL,
			Secret: cfg.WebhookSecret,
		},
		Logger:           logger,
		RefreshCooldown:  cfg.RefreshCooldown,
		PostTTL:          cfg.PostTTL,
		FeedDefaultLimit: cfg.FeedDefaultLimit,
		FeedMaxLimit:     cfg.FeedMaxLimit,
	})

	httpServer := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           srv,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	errCh := make(chan error, 1)
	go func() {
		logger.Info("listening", "port", cfg.Port, "store", cfg.Store, "user_id", cfg.UserID)
		if err := httpServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
		}
		close(errCh)
	}()

	select {
	case <-ctx.Done():
		logger.Info("shutdown signal received")
	case err := <-errCh:
		if err != nil {
			return err
		}
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := httpServer.Shutdown(shutdownCtx); err != nil {
		return err
	}
	return nil
}

func openStore(ctx context.Context, cfg config.Config, logger *slog.Logger) (store.Store, error) {
	switch cfg.Store {
	case config.StoreMemory:
		logger.Info("using in-memory store")
		return store.NewMemory(), nil
	case config.StoreFirestore:
		logger.Info("using firestore store", "project", cfg.GCPProject, "database", cfg.FirestoreDatabase)
		return store.NewFirestore(ctx, cfg.GCPProject, cfg.FirestoreDatabase)
	default:
		return nil, errors.New("unknown store")
	}
}

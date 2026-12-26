import AuthenticationServices
import SwiftUI
import SiftCore

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var baseURLString = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://sift.example.com", text: $baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Save URL") { saveURL() }
                } header: {
                    Text("Backend")
                } footer: {
                    Text("The backend URL is stored on this device. Use an http or https address.")
                }

                if model.hasBackendURL {
                    Section {
                        SignInWithAppleButton(.signIn) { request in
                            request.requestedScopes = []
                        } onCompletion: { result in
                            handleAppleResult(result)
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(height: 44)
                        .disabled(model.isSigningIn)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

                        if model.isSigningIn {
                            ProgressView("Signing in…")
                        }
                    } header: {
                        Text("Account")
                    } footer: {
                        Text("Sift uses Sign in with Apple. Session tokens stay in memory and the iOS Keychain.")
                    }
                }

                if let message = model.sessionMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                } else if let signInError = model.signInError {
                    Section {
                        Text(signInError)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Sift")
            .onAppear {
                baseURLString = model.settings.baseURLString
            }
        }
    }

    private func saveURL() {
        errorMessage = nil
        Task {
            do {
                try await model.saveSettings(baseURLString: baseURLString)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func handleAppleResult(_ result: Result<ASAuthorization, Error>) {
        errorMessage = nil
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8),
                  !identityToken.isEmpty
            else {
                errorMessage = "Sign in with Apple did not return an identity token."
                return
            }
            Task { await model.signInWithApple(identityToken: identityToken) }
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == ASAuthorizationError.errorDomain,
               nsError.code == ASAuthorizationError.canceled.rawValue {
                return
            }
            errorMessage = "Sign in with Apple failed. Try again."
        }
    }
}

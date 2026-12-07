# AuthBridgeKit

An iOS 18+ CocoaPod for Apple authorization, Google OAuth, and Firebase REST token exchange. It includes Keychain stores for first-authorization Apple profile fields and Apple session bindings.

```ruby
pod 'AuthBridgeKit', '0.1.0'
```

Supply the Firebase API key to `FirebaseIdentityProviderClient`. Its default bundle identifier comes from the host application and can be overridden or omitted. For Google authorization, supply `OAuthFirebaseConfiguration` and the callback schemes registered by the app. Use `AppleSignInClient.credentialRevokedNotification` to observe Apple's credential-revoked notification.

. The session store continues using `com.mevon.apple.session`. The host adapters also supply the warning logger, Firebase and Google configuration, and the account session and web sign-in workflows.

# EncryptedStorageKit

An iOS 18+ CocoaPod providing configurable Keychain-backed AES-GCM defaults and device identity (`Core`), with optional encrypted databases (`SQLCipher`, SQLCipher 4.8.0). Use `pod 'EncryptedStorageKit/Core'` when a database is not required.

Create `EncryptedDefaults.Configuration` with stable application-owned Keychain service, account, marker and database salt. Persist these identifiers across upgrades, since changing them makes existing encrypted data inaccessible. `DeviceIdentityResolver.Configuration` similarly defines migration keys. Pass a key-derivation closure that returns exactly 32 bytes of raw key data to `EncryptedDatabase`. Keep a consistent storage instance for the same Keychain configuration. The caller owns database naming and lifecycle.

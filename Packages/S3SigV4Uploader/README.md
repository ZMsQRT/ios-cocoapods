# S3SigV4Uploader

An iOS 18+ Swift CocoaPod for AWS Signature V4 and S3-compatible PUT uploads. Add `pod 'S3SigV4Uploader', '0.1.0'` to your Podfile.

Create `S3Credentials` with a bucket, HTTPS endpoint and access keys, then call `S3Uploader().upload(data:key:contentType:credentials:)` or the file URL overload. `S3Signer` exposes signing helpers; the uploader also supplies object and public URL helpers. Protect credentials and keep files unchanged during uploads.

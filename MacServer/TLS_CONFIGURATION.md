# PhotoSink TLS configuration

PhotoSink uses Python's standard TLS server context. The iOS client uses normal `URLSession` certificate and hostname validation.

## Required files

- `server-fullchain.pem`: the leaf certificate followed by required intermediate certificates.
- `server-key.pem`: the matching unencrypted private key, restricted to the service account.

Configure:

```bash
export PHOTOSINK_TLS_CERT="/Users/YOUR_USER/PhotoSink/tls/server-fullchain.pem"
export PHOTOSINK_TLS_KEY="/Users/YOUR_USER/PhotoSink/tls/server-key.pem"
export PHOTOSINK_PUBLIC_HOST="photos.example.net"
```

The DNS name entered or discovered by the iOS app must be covered by the certificate Subject Alternative Name. A certificate for `photos.example.net` will not validate when the app connects to `192.168.1.20` or `mac-mini.local` unless those names are also present in the certificate.

## Recommended deployment patterns

### Publicly trusted certificate with private DNS

Use a real domain under your control, obtain a publicly trusted certificate, and make the hostname resolve to the Mac mini's private address only inside the home or office network. This avoids installing a private CA on every iPhone.

### Private CA

Issue the server certificate from an internal CA, install the CA certificate on managed iPhones, and explicitly trust that CA according to the device-management policy. Never install or distribute the server private key to a client device.

## Verification

After restarting the server, test from another machine on the LAN:

```bash
curl --fail --user "photosink:YOUR_PASSWORD" \
  https://photos.example.net:8787/v1/health
```

Do not use `curl -k` as a production validation step; it suppresses the same trust failures the iOS app is designed to enforce.

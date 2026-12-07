# agterm push relay

A Cloudflare Worker that forwards agterm's "needs you" alerts from hosts to the agterm iPhone app through Apple's push
service (APNs). It exists because the APNs signing key cannot ship inside open-source agterm: the relay holds the key,
hosts hold only sealed registrations the relay minted.

Only the agterm iPhone app can enroll. The phone proves it is a genuine App Store, TestFlight or ad-hoc build with Apple App
Attest, and the relay keeps no state: credentials and registrations are AES-GCM sealed under one secret.

## Routes

- `GET /challenge`: a signed challenge, valid 5 minutes.
- `POST /attest {keyId, attestation, challenge}`: verifies the App Attest attestation against Apple's pinned root and
  returns an app credential (the attested public key, sealed, no expiry).
- `POST /register {credential, clientData, assertion}`: verifies an App Attest assertion over the exact `clientData`
  text (`{"v":1,"op":"register","challenge","token","host"}`) and returns a registration for that device token and
  host, expiring 30 days after the challenge was issued.
- `POST /push {registration, hostName, sessionName, window, session, pane, question?, expiresIn}`: sends
  `<hostName>: <sessionName> needs you`. `410` means the phone is gone and the host should drop the registration.

## Secrets and bindings

- `APNS_KEY`: the `.p8` key from the Apple developer account, PEM text.
- `APNS_KEY_ID`: that key's id.
- `SEAL_KEY`: 32 random bytes, base64url. Rotating it voids every credential and registration.
- `PUSH_LIMIT`: rate limiting binding, 30 sends a minute per device token.

## Develop and deploy

```bash
npm ci
npm test        # node --test test/
cf dev          # local workerd
cf deploy       # push.agterm.com; workers.dev and preview URLs stay off
```

The Workers Free plan allows 10 ms of CPU per request; an attestation check takes about 5 ms in warm Node, which says
nothing certain about the deployed Worker.

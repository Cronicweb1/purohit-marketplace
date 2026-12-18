# Video KYC workspace

The same Worker also hosts the **Admin portal** at `/admin`. Admins can manage
verification decisions and the shared rituals, cities and institution
catalogues used by the Flutter app. Portal writes go through Supabase with the
signed-in admin JWT and existing RLS policies; no service-role key is shipped
to the browser. Ritual and city edits invalidate the optional Redis catalogue
cache. The Flutter app subscribes to Supabase Realtime for rituals, cities and
institutions so open screens refresh after those changes. Apply migration
`0017_reference_catalog_realtime.sql` after migrations `0014`–`0016` to add
those tables to the `supabase_realtime` publication.

A responsive Cloudflare Worker app for reviewers and applicants. Both sign in with their existing Supabase account. Password and email OTP sign-in are supported. Reviewers have `app_metadata.role` set to `kyc_reviewer` or `admin` by a trusted administrator. Never assign this through user-editable metadata.

## Workflow

1. A reviewer invites a pending Purohit from the workspace.
2. The applicant signs in, opens the invitation and consents to live audio/video and private still-image capture.
3. The reviewer requests ID front, ID back, an academic transcript or a named custom transcript. The applicant switches cameras if needed, takes a photo, previews it and uploads it. Repeat for each page or document.
4. The reviewer reviews private images and completes the interview. An admin still makes the final approval in the existing verification console. The existing identity and training requirements remain in force.
5. Either party can leave. The applicant leaving cancels the interview. Cancel and reinvite if a browser or connection fails.

The workspace does not record calls. Completion requires an ID front capture. Aadhaar and Voter ID also require the back. PAN requires only the front. Passport uses the photo page. Driving licence and ration card allow an optional back when relevant. The ID type is copied from registration when the invitation is created. Reviewers must manually verify the person's identity, transcript authenticity and Guru references. Captures supplement the registration evidence.

## Deployment

Apply migrations 0014, 0015, and 0016 in order after reviewing rollout impact. Existing approved profiles remain approved. Existing pending applicants may need to resubmit training evidence. After 0015, new approvals also require a completed interview. Migration 0016 adds assigned-reviewer access, internal review notes, transcript-photo evidence, and atomic admin status decisions. Reviewers can read only cases assigned through their interviews; only admins can approve or reject.

Deploy this directory as a separate Worker with Wrangler. Set `SUPABASE_URL` and `SUPABASE_ANON_KEY` to the project's public client values. Never use the service-role key. Configure a custom domain and share its HTTPS address with applicants and reviewers. The existing public showcase Worker remains unchanged.

WebRTC needs a TURN relay for restrictive networks. Set `ICE_SERVERS_JSON` to an array of WebRTC ICE server configurations for testing. For production, use an authenticated credential-minting endpoint with short-lived TURN credentials instead of embedding permanent relay credentials. Without TURN, the default STUN configuration will fail on some networks.

Before launch, configure privacy notice, retention/deletion procedures, access reviews and a support process. Test on real Android/iOS browsers and restrictive networks, including denied permissions, consent withdrawal, signed image access and role isolation. Images are stored in a private bucket. No automated identity verification or bank-grade certification is implied.

To expose the workspace link in the Flutter registration and admin screens, build with `--dart-define=KYC_WEB_URL=https://your-kyc-host.example` after configuring the Worker.

## Android release signing

The release workflow reads four environment secrets from the protected `android-release` environment: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` and `ANDROID_STORE_PASSWORD`. Restrict this environment to version tags matching `v*` and require a reviewer. GitHub Actions pull requests and ordinary branch builds use `android-ci`, which must contain no signing secrets. Tag builds fail if the secrets are missing and pause for review before accessing them. The build number comes from the monotonically increasing GitHub Actions run number so Android accepts each release as a newer update. Keep a secure backup of the keystore and passwords. Losing the key prevents upgrades signed with it. The current APK was signed with a temporary CI debug key, so moving from it to the persistent release key requires a one-time uninstall and reinstall. Future releases using the persistent key install as updates.

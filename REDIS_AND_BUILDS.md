# Redis and mobile builds

Supabase remains the source of truth for accounts, verification, job postings,
applications, assignments and messages. The optional `reference-catalog`
Edge Function caches only active public ritual and city lists in Upstash for
60 seconds. It falls back to Supabase when Redis is unavailable. The Flutter
client calls the function and falls back to its existing RLS-protected queries
if the function is unavailable. No Redis credential is included in the app.

Set `UPSTASH_REDIS_REST_URL` and `UPSTASH_REDIS_REST_TOKEN` in the Supabase
project's Edge Function secrets. Deploy the function with JWT verification
enabled. The response has an X-Catalog-Cache header with HIT, MISS or BYPASS.

## Marketplace workflow

Families post requirements, approved Purohits apply with a quote, families
select an applicant, and the selected pair can message. Applications and
assigned jobs remain separate. The current selection implementation makes
three database writes. A future improvement is an atomic, authorized
Postgres RPC to prevent concurrent selections and partial updates.

## Builds

Android CI produces a test APK. iOS CI packages an unsigned device IPA for
inspection and subsequent signing. An unsigned IPA cannot be installed on a
normal iPhone or submitted to TestFlight. Store distribution requires the
appropriate Apple and Android signing configurations.

GitHub Actions uses SUPABASE_URL and SUPABASE_ANON_KEY repository secrets to
configure the app. Keep service-role and Redis tokens on the backend.

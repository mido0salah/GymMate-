#!/bin/sh
# Start command for hosted test servers (Render): update the database, add the
# demo gyms and coaches once when SEED_DEMO=true, make sure the private storage
# buckets exist (safe to repeat), then run the API.
set -e
if [ "$SEED_DEMO" = "true" ]; then
  node dist/db/seed.js
else
  node dist/db/migrate.js
fi
if [ -n "$SUPABASE_URL" ] && [ -n "$SUPABASE_SERVICE_ROLE_KEY" ]; then
  node dist/scripts/setup-storage.js || echo "storage buckets: setup failed, uploads may not work"
fi
exec node dist/server.js

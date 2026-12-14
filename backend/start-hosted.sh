#!/bin/sh
# Start command for hosted test servers (Render): update the database, add the
# demo gyms and coaches once when SEED_DEMO=true, then run the API.
set -e
if [ "$SEED_DEMO" = "true" ]; then
  node dist/db/seed.js
else
  node dist/db/migrate.js
fi
exec node dist/server.js

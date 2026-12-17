#!/usr/bin/env bash
# Prints the OIDC claims a registry's trusted publishing reads. Never the token.
set -euo pipefail
audience="$1"
token="$(curl --fail --silent --show-error -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" | jq -r .value)"
python3 -I -c '
import base64, json, sys
part = sys.argv[1].split(".")[1]
part += "=" * (-len(part) % 4)
claims = json.loads(base64.urlsafe_b64decode(part))
keep = ["aud", "repository", "repository_owner_id", "workflow_ref", "job_workflow_ref", "ref", "event_name", "environment", "run_attempt"]
print(json.dumps({k: claims.get(k) for k in keep}, indent=2))
' "$token"

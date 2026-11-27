# Sourced from ~/.bashrc and ~/.profile inside the Codespace.
# GitHub upper-cases Codespaces secret names, but the Flagsmith CLI looks for the
# host-scoped name with the host in lower case. Map one to the other.
# Over SSH the secret is not in the environment, so read it from the Codespaces secrets file (base64).
export PATH="$HOME/.local/bin:$PATH"
export FLAGSMITH_API_URL="${FLAGSMITH_API_URL:-http://localhost:8000}"
if [ -z "${FLAGSMITH_API_KEY_localhost_8000:-}" ]; then
  if [ -n "${FLAGSMITH_API_KEY_LOCALHOST_8000:-}" ]; then
    export FLAGSMITH_API_KEY_localhost_8000="$FLAGSMITH_API_KEY_LOCALHOST_8000"
  elif [ -f /workspaces/.codespaces/shared/.env-secrets ]; then
    _fs_key="$(grep '^FLAGSMITH_API_KEY_LOCALHOST_8000=' /workspaces/.codespaces/shared/.env-secrets | cut -d= -f2- | base64 -d 2>/dev/null)"
    [ -n "$_fs_key" ] && export FLAGSMITH_API_KEY_localhost_8000="$_fs_key"
    unset _fs_key
  fi
fi

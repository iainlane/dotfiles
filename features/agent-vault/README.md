# Agent Access on Ancaster

The listener reads Password Manager items as the dedicated Bitwarden account.
Bitwarden controls which items that account can read. Ancaster accepts reads
from one configured Agent Access identity. Neither side requires `aac` or `bw`.

## Set up

1. Generate the identity as the agent's operating system user.
   - With `agent-vault`, install the flake package and run
     `agent-vault --state-directory "$HOME/.local/state/agent-vault" fingerprint`.
     Keep that state directory between runs.
   - With AAC, run `aac connect` in a terminal and press Esc to exit. The
     command creates the identity when it starts. Run
     `aac connections list --client-type remote` and use the fingerprint next to
     `Your identity`. Keep AAC's state directory between runs.
2. Create `ancaster/host-agent-vault.yaml` in `dotfiles-secrets` and encrypt it
   for Ancaster's host key. Set `agent_fingerprint` to the fingerprint from the
   previous step. For `relay_url`, use `wss://ap.lesspassword.dev`, the [relay
   documented by Bitwarden], or specify your own Agent Access relay. Set
   `client_id`, `client_secret` and `master_passphrase` to the dedicated
   account's credentials. For the US cloud, use the default endpoints. Set
   `dotfiles.agentVault.apiUrl` and `dotfiles.agentVault.identityUrl` for
   another Bitwarden deployment. Update the flake's secrets input and deploy
   Ancaster.
3. Pair the agent using the same client as in step 1.

### One-time token with Agent Vault

Transfer the one-time pairing token from the root-readable file
`/run/agent-vault/pairing-token` to a temporary file readable only by the agent.
The suffix after the underscore in the token is the listener's fingerprint. Run
the following command as the agent, then delete the temporary file:

```sh
agent-vault --state-directory "$HOME/.local/state/agent-vault" pair \
  --relay "$relay" --listener "$listener" --token-file "$token_file"
```

The service removes the token after pairing. If the token expires before
pairing, restart `agent-vault.service` to generate a new token.

### Short rendezvous code with Agent Vault

On Ancaster, use the running, unpaired listener to request a code:

```sh
sudo "$(command -v agent-vault)" --state-directory /var/lib/agent-vault rendezvous
```

Keep that command open. Give the agent the code and relay URL. The code expires
after five minutes and the relay lets the agent redeem it once. Run this command
as the agent:

```sh
agent-vault --state-directory "$HOME/.local/state/agent-vault" pair \
  --relay "$relay" --rendezvous-code "$code"
```

Each command prints a six-character handshake fingerprint. Exchange the two
fingerprints over a channel you already trust. Both displays should show the
same value. Enter the fingerprint from the other device at each prompt. You have
one minute once the fingerprint appears. In an interactive terminal, the
countdown switches from the code's lifetime to the confirmation deadline. Both
commands must succeed. Save the listener identity that the agent command prints
for `run --listener`.

Requesting a code invalidates the outstanding token. If the code expires,
verification fails, or you cancel, systemd restarts the listener and issues a
new token. You can then request another code. Pairing is the only step that
requires fingerprint confirmation. If Ancaster cannot save the connection, the
service restarts. Fix the reported storage error before pairing again.

### Pair with AAC

For a short code, run the Ancaster `rendezvous` command above and keep it open.
On the agent's machine, run:

```sh
aac connect --proxy-url "$relay" --verify-fingerprint --token "$code"
```

Compare the six-character handshake fingerprint on both terminals. Enter the
matching value on Ancaster and confirm the match in AAC within one minute. Wait
for both commands to confirm pairing. AAC saves the session under its remote
client identity.

For a one-time token, start `aac connect --proxy-url "$relay"`. Choose
`New connection (enter token)` if AAC shows a session picker. Enter the full
token from `/run/agent-vault/pairing-token` in the prompt.

[relay documented by Bitwarden]:
  https://github.com/bitwarden/agent-access/blob/3b000d15af71be5ddcf8893b099f3a66d386be9d/CONTRIBUTING.md

## Use

The agent can request a login on its saved AAC session:

```sh
aac connect --proxy-url "$relay" --domain example.com
```

The listener applies the [Bitwarden CLI's item search] to vault data from the
dedicated account and skips items restricted by Bitwarden organisation policy.
If several items match, use `--id` with the intended item's UUID. When AAC has
several sessions, add `--session` with the listener's fingerprint. The listener
excludes trashed items from every query, including UUID lookups.

With `agent-vault run`, request a credential field by exact item name or UUID.
The client sends the value to the consumer's standard input. For example,
`docker login` accepts a registry password on standard input:

```sh
agent-vault --state-directory "$HOME/.local/state/agent-vault" run \
  --relay "$relay" --listener "$listener" --item "Registry login" \
  --field password -- docker login registry.example --username ci --password-stdin
```

Each request uses a fresh Bitwarden sync. Manage item access in Bitwarden. To
replace the paired agent, change `agent_fingerprint` in the secrets file and
deploy Ancaster. The service will issue a token for the new identity.

[Bitwarden CLI's item search]:
  https://github.com/bitwarden/clients/blob/cli-v2026.11.1/libs/common/src/vault/services/search.service.ts#L97-L156

## Reset pairing

If pairing fails after Ancaster has saved its part of the exchange, or the agent
loses its pairing data, reset the pairing on Ancaster. The command keeps the
listener's identity and clears its saved connection. Restart the service and
pair again with the same agent identity. If AAC still has a stale session, use a
new token or code to pair again. AAC reuses its existing identity.

```sh
sudo systemctl stop agent-vault.service
sudo "$(command -v agent-vault)" --state-directory /var/lib/agent-vault reset-pairing
sudo systemctl start agent-vault.service
```

The vault adapter uses the [internal Password Manager SDK]. Bitwarden does not
provide a stable API for this SDK. Verify the login and organisation item reads
when updating the SDK or changing the account's encryption configuration.

[internal Password Manager SDK]: https://github.com/bitwarden/sdk-internal

# Table Time

Books game sessions for Discord servers. Bookings live in Table Time's own
database and are copied out to Discord and to members' calendars.

Phoenix LiveView, Ash, Postgres and Oban. Hosted at
<https://tabletime.ulfurinn.net>.

## Local development

Needs Postgres reachable as the current user without a password.

```sh
mix setup
iex -S mix phx.server   # http://localhost:4000
```

Locally one node runs both roles (web and bot). Use the **dev** Discord
application, never the prod one: two processes connected with the same token
both receive and handle every event.

```sh
export DISCORD_TOKEN=... DISCORD_CLIENT_ID=... DISCORD_CLIENT_SECRET=...
```

Its OAuth2 redirect URL is `http://localhost:4000/auth/user/discord/callback`
(prod: `https://<PHX_HOST>/auth/user/discord/callback`); add it under OAuth2 →
Redirects in the Developer Portal. Logging in needs `DISCORD_TOKEN` too: the
login lists the servers the user shares with the bot, and only those appear
in Table Time.

To use the bot locally, set `DEV_GUILD_IDS` to the comma-separated IDs of your
test servers: slash commands are registered there, where changes show at once.
Without `DISCORD_TOKEN` everything but the bot runs.

## Discord

Invite the bot with the `bot` and `applications.commands` scopes and these
permissions: View Channels, Send Messages, Embed Links, Create Public Threads,
Send Messages in Threads, Create Events and Manage Events. It needs no
privileged intents. Manage Events lets it take over events people make by hand
in Discord and keep them in step with Table Time; without it, it asks, and
explains what's missing when someone says yes.

The home page (for people without servers) and the server switcher have a link
for that. In dev it has the scopes and permissions. In prod it only has the
application's ID, so set them in the Developer Portal, under Installation →
Default Install Settings, for Guild Install. Without `DISCORD_CLIENT_ID` there's
no link.

Someone with Manage Server then runs `/tabletime-setup` to choose the booking
channel and the server's time zone. Until then the bot answers nothing else.

- Each session gets a Scheduled Event and a message with Join and Leave. An
  AshOban trigger (`Session.sync_discord`) sends the whole desired state, so
  it's idempotent; a version counter keeps edits made during a sync.
- Deleting or cancelling the event in Discord before it begins cancels the
  session.
- "Interested" on the event is copied back as interest. It isn't a commitment.
- `/tabletime book | edit | cancel | sessions | calendar`. Commands, buttons and forms run
  the same Ash actions as the web, as the Discord user.
- Late changes are announced in the thread on the session's message.

Nostrum only holds the gateway connection, and only
`TableTime.Discord.Consumer` knows its structs. REST calls go through Req
(`TableTime.Discord.API`).

## Calendar feeds

`/ics/g/<token>.ics` has a server's sessions, `/ics/u/<token>.ics` those a user
hosts or goes to in all their servers (`?interested=1` adds interest,
`?guild=<id>` keeps one server). The token is the only key. It can be replaced
in the settings, and these paths aren't logged. They must never change:
subscriptions keep them.

- Sessions leave the feeds 30 days after they end. Cancelled ones stay until
  then, marked as cancelled.
- `Session.calendar_sequence` counts the changes calendars show. A change to
  something new in the feed has to bump it (`Changes.BumpCalendarVersion`).
- `TableTime.Feeds.ICS` writes the text. Tests check it strictly, and parse it
  with `ical`.

## Domain

The booking core is built with Ash. `TableTime.Accounts` holds users (one per
Discord account, created at login or on first contact with the bot), their
Discord identities and their guild memberships. `TableTime.Scheduling` holds
guilds and, scoped to each guild through Ash attribute multitenancy, venues,
sessions, participants and interest. Every change goes through an Ash action
with policies (members book, hosts edit, members who can manage events
moderate) and is broadcast over PubSub on `guild:<id>:sessions` /
`guild:<id>:venues`.

## Deploying

Merging to `main` deploys. `.github/workflows/build.yaml` tests, builds a
multi-platform image to GHCR, and points the Argo CD app `tabletime` at the
new image digest. The manifests are the `applications/tabletime` chart in the
cluster repo.

To deploy a specific image by hand:

```sh
argocd app set argocd/tabletime -p image.digest=sha256:...
```

Migrations run in an init container of the `web` pods (`bin/migrate`).

## Roles

The same image runs as two Deployments:

- `web`: LiveView, feeds, OAuth. Scales freely.
- `bot` (`BOT_ENABLED=true`): one replica with the `Recreate` strategy, so two
  Discord gateway connections never overlap. It runs the `discord` Oban queue,
  so all the bot's Discord REST calls come from one node; `web` only enqueues
  to it.

The nodes are clustered with libcluster, through a headless Service
(`CLUSTER_SERVICE`), so that changes made on the bot reach the web's LiveViews.

## Runtime environment

All set in `config/runtime.exs`.

| Variable | Notes |
|---|---|
| `DATABASE_URL` | required in prod |
| `DATABASE_CA_CERT` | path to the Postgres CA; turns on verified TLS |
| `POOL_SIZE` | default 10 |
| `SECRET_KEY_BASE` | required in prod |
| `TOKEN_SIGNING_SECRET` | required in prod (AshAuthentication tokens) |
| `PHX_HOST` | required in prod; the only source of the public host, so all absolute URLs come from it |
| `PHX_ALLOWED_HOSTS` | comma-separated LiveView origins, default `PHX_HOST`; list both hosts during a domain move |
| `BOT_ENABLED` | `true` on the bot pod; defaults to `true` in dev, `false` elsewhere |
| `COMMAND_SCOPE` | where the bot registers slash commands: `global`, or `guilds` for `DEV_GUILD_IDS`; defaults to `guilds` in dev, `global` elsewhere |
| `DEV_GUILD_IDS` | comma-separated server IDs for `COMMAND_SCOPE=guilds` |
| `CLUSTER_SERVICE` | headless Service to find the other nodes through; unset means no clustering |
| `POD_IP`, `RELEASE_COOKIE` | the node's name and the cookie all nodes share, when clustered |
| `DISCORD_TOKEN`, `DISCORD_CLIENT_ID`, `DISCORD_CLIENT_SECRET` | Discord application credentials |

Probes: `/healthz` (liveness, no database) and `/readyz` (readiness, checks
the database).

## Credits

The meeple icon (`priv/static/images/meeple.svg`, the favicon and the Discord
avatars in `docs/brand/`) is
[Meeple by Delapouite](https://game-icons.net/1x1/delapouite/meeple.html)
from game-icons.net, licensed
[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/), recoloured. The
avatars are teal for the prod Discord app and red for the dev one. Each app's
Developer Portal description carries the same credit.

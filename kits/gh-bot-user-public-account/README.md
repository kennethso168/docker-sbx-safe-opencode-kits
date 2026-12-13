# gh-bot-user-public-account

Default-deny egress mixin for the **bot / fork / pull-request** workflow: an automated bot
account works on behalf of a human user account. The bot gets full access to its own
repositories, the ability to file and discuss issues and pull requests against the user's
repositories (PRs flow from the bot's fork to the user's upstream), and read-only access to
everything else on GitHub. The user reviews and merges; the bot can never merge into, or push
code directly to, the user's repositories.

Like [`github-single-account`](../github-single-account/), the kit covers git over HTTPS, the
REST API, and raw reads, ships an optional proxy-managed `github` credential, and contributes
agent context describing the workflow and its REST-only recipes.

## Kit args

| Arg | Required | Pattern | Meaning |
|---|---|---|---|
| `botAccount` | yes | GitHub login (≤39 chars, alphanumeric ends, inner hyphens) | The account running the sandbox. Full access: all REST methods and git push on its own repositories. |
| `userAccount` | yes | same | The account whose repositories receive issues and pull requests. |

The patterns deliberately exclude `/`, `:`, and `*` so an argument value cannot escape its path
prefix or turn a bounded entry into a wildcard.

```sh
sbx secret set github -t "<bot-account-fine-grained-pat>"

sbx run <agent> . \
  --kit ghcr.io/<owner>/gh-bot-user-public-account:latest \
  --kit-arg gh-bot-user-public-account.botAccount=<bot> \
  --kit-arg gh-bot-user-public-account.userAccount=<user>
```

## Access tiers

| Tier | REST API (api.github.com) | git (github.com) | raw |
|---|---|---|---|
| `<bot>` repos | `ANY` on `/repos/<bot>/**` | clone **and push** | GET |
| `<user>` repos | GET/HEAD everywhere; create/edit/comment on issues; create/edit/comment/review on pull requests; `forks`; `update-branch` | fetch/clone only | GET |
| any other account | GET/HEAD | fetch/clone only | GET |

## Nuances

- **The token is the bot's, and it authorizes everything.** The network policy determines *which
  requests* leave the sandbox; GitHub still decides what the injected token may do. It is suggested
  to use a **fine-grained PAT on the bot account** (contents read-write and issues/pull-requests
  read-write where needed, nothing more): the read-only tier reads *with the bot's token*, so
  any private repository the bot is a collaborator on is readable in the sandbox even though it
  belongs to someone else. The user account contributes no credentials.
- **The bot cannot merge.** `PUT /repos/<user>/**/pulls/**/merge` is an explicit `deny` entry:
  even composed with another kit that grants `api.github.com` bare, merging into the user's
  repositories stays refused. The user reviews and merges.
- **The bot cannot push to the user's repositories.** `git-receive-pack` under `<user>/**` is
  explicitly denied; the only push-capable grant in the kit is the bot's own namespace. Code
  reaches the user exclusively through a pull request from the fork.
- **No deletion under the user's repositories.** Writes there are POST/PATCH/PUT only, so issues,
  comments, reviews and branches cannot be deleted. "Full access" on the **bot's** repos is the
  literal kind: `ANY`, DELETE included.
- **Forking is allowed on purpose.** `POST /repos/<user>/**/forks` creates the fork in the
  *authenticated* account — the bot — which is the prerequisite of the fork → PR flow. It
  creates a repository on the bot side (which the policy already fully governs), never modifies
  the user's repository.
- **Reviewing is included in "comment".** `POST /repos/<user>/**/pulls/**` carries pull request
  reviews (including `APPROVE`/`REQUEST_CHANGES`), inline review comments, review-thread
  replies/resolve, and reviewer requests, alongside PR conversation comments (which live under
  the issues prefix).
- **`update-branch` is the only PUT allowed under the user's namespace.** It syncs the PR head —
  the bot's own branch — with the base; it does not write the user's base branch.
- **GraphQL is denied outright.** A GraphQL body names the user and repository inside the POST
  payload, which no path bound can filter, so `api.github.com/graphql` is refused. Some `gh`
  commands (`gh pr create`, `gh pr edit`, `gh issue list`, …) use GraphQL and will fail; the kit's
  agent context carries the `gh api` REST equivalents.
- **Read-only means cloneable.** Fetching any repository over HTTPS requires
  `POST .../git-upload-pack`, so the read-only tier includes that exact POST endpoint on every
  repository; the push endpoint (`git-receive-pack`) is admitted nowhere outside the bot's
  namespace.
- **Deep pagination may stall.** `--paginate` next-page links can use
  `/repositories/<id>/...`, which this policy does not route. Prefer `per_page=100` and narrow
  filters.
- **Still not explicitly allowed, as in `github-single-account`:** `objects.githubusercontent.com`
  (release assets), `gist.githubusercontent.com`, `codeload.github.com`, and SSH to `github.com:22`.
  Package-manager and AI-service egress come from the separate `network-allow-*` kits.
- **`botAccount` == `userAccount` degenerates gracefully.** The pattern args cannot express
  "not equal"; if the two are the same login, the tiers collapse and that account simply has
  full access.

# GitHub — bot fork/PR workflow

This sandbox runs as a **bot** account proposing changes to a **user** account's repositories
through forks and pull requests. Three access tiers apply at the network boundary; GitHub-side
token permissions apply on top of them.

## Network policy

| Tier | Repositories | Grants |
|---|---|---|
| Bot (`botAccount`) | owned by the bot | Full: REST API (all methods), git clone **and push**, raw reads |
| User (`userAccount`) | owned by the user | Issue read/write/comment; pull request create/read/comment/modify; fork the repo; sync the PR branch (`update-branch`) |
| Everyone else | any other account | Read-only: REST/raw `GET`, clone/fetch (`git-upload-pack`) |

Intentionally refused, regardless of token permissions:

- **Merging a pull request into the user's repositories** — the user reviews and merges.
- **Pushing git refs directly to the user's repositories** — changes arrive only via pull
  request from the bot's fork.
- **Deleting anything under the user's repositories** — issues, comments, reviews and branches
  cannot be destroyed; DELETE is not granted there.
- **The GraphQL API** (`api.github.com/graphql`) — it names the user and repository in the POST
  payload, which no path bound can filter. Many `gh` commands use it and will fail; use `gh api`
  with the REST endpoints below.
- `objects.githubusercontent.com` (release-asset signed URLs), `gist.githubusercontent.com`,
  `codeload.github.com`, and SSH (`github.com:22`).

## Identity and token

Every request is authenticated as the **bot** — the sandbox secret is the bot's token, injected
by the proxy. The user account contributes no credentials here. Because the read-only tier reads
with the bot's token, any *private* repository the bot can already read is readable in the
sandbox too; pair the kit with a fine-grained PAT on the bot account to limit that.

## Setup

```bash
BOT=$(gh api /user --jq '.login')   # the bot account configured in the kit
OWNER=<user-account>                # the user account configured in the kit
REPO=my-app                         # a repository owned by the user
```

`gh api` defaults to GET. Adding `-f`, `-F`, or `--input` defaults the request to POST unless you
specify `-X`. Use `-f` for strings, `-F` for typed values or file input, and repeated quoted
`'key[]=value'` arguments for arrays. See the [`gh api` manual](https://cli.github.com/manual/gh_api).

`--paginate` follows GitHub's `Link` headers; it does not require access to `/rate_limit`. A
next-page URL can use `/repositories/<id>/...` instead of `/repos/<owner>/<repo>/...`, so this
sandbox may block subsequent pages. Prefer `per_page=100` and narrow queries over deep pagination.

## Fork → pull request workflow

### 1. Ensure the bot has a fork

Forking is asynchronous; poll for the fork before cloning it.

```bash
gh api "repos/$BOT/$REPO" --jq .full_name 2>/dev/null ||
  gh api -X POST "repos/$OWNER/$REPO/forks" --jq .full_name
```

### 2. Clone from upstream, push to the fork

```bash
git clone "https://github.com/$OWNER/$REPO.git" work
cd work
git remote rename origin upstream
git remote add origin "https://github.com/$BOT/$REPO.git"
git checkout -b fix/checkout-lock
# edit, then:
git add -A && git commit -m "Remove the stale lock before checkout"
git push -u origin fix/checkout-lock        # pushes to the fork, not upstream
```

### 3. Open a cross-repository pull request

The `head` is namespaced with the bot account. The PR targets the user's repository, so the
path is `repos/$OWNER/$REPO/pulls`.

```bash
gh api "repos/$OWNER/$REPO/pulls" \
  -f title="Fix flaky checkout" \
  -f head="$BOT:fix/checkout-lock" \
  -f base=main \
  -f body="Closes #42. Removes the stale lock before checkout."
```

### 4. Follow up while the PR is open

The user reviews and merges; the bot reacts to feedback.

```bash
# Reply on the PR conversation (issue-comments endpoint; PRs are issues):
gh api "repos/$OWNER/$REPO/issues/7/comments" -F body=@- <<'EOF'
Rebased and addressed the review note on `run_checkout`.
EOF

# Keep the PR branch current with the base (no merge of the PR itself):
gh api -X PUT "repos/$OWNER/$REPO/pulls/7/update-branch"

# Edit the PR description:
gh api -X PATCH "repos/$OWNER/$REPO/pulls/7" -f body="Updated. Closes #42."
```

## Issues on the user's repositories

### Show issues

The repository issues endpoint includes pull requests. Filter them out using the `pull_request`
field.

```bash
gh api "repos/$OWNER/$REPO/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request == null) | {number, title, labels: [.labels[].name]}'

# One issue and its comments
gh api "repos/$OWNER/$REPO/issues/42"
gh api "repos/$OWNER/$REPO/issues/42/comments?per_page=100" \
  --jq '.[] | "@\(.user.login): \(.body)"'
```

### Create and update issues

```bash
gh api "repos/$OWNER/$REPO/issues" \
  -f title="Flaky checkout test" \
  -f body="Fails about 1 in 10 times on CI." \
  -f 'labels[]=bug'

# Retitle and close
gh api -X PATCH "repos/$OWNER/$REPO/issues/42" \
  -f title="Flaky checkout test (fixed in 1.4)" \
  -f state=closed \
  -f state_reason=completed

# Replace all labels (PUT replaces the entire set)
gh api -X PUT "repos/$OWNER/$REPO/issues/42/labels" -f 'labels[]=bug' -f 'labels[]=wontfix'

# Comment (body from stdin)
gh api "repos/$OWNER/$REPO/issues/42/comments" -F body=@- <<'EOF'
Reproduced with the steps above. Root cause: a stale lock file.
EOF
```

Deleting issues or comments is blocked by the sandbox; close instead of delete.

## Pull requests on the user's repositories

### Show pull requests

```bash
gh api "repos/$OWNER/$REPO/pulls?state=open&per_page=100" \
  --jq '.[] | {number, title, head: .head.ref, draft}'

# One PR, its reviews, inline comments, and conversation
gh api "repos/$OWNER/$REPO/pulls/7"
gh api "repos/$OWNER/$REPO/pulls/7/reviews?per_page=100" \
  --jq '.[] | {user: .user.login, state, body}'
gh api "repos/$OWNER/$REPO/pulls/7/comments?per_page=100" \
  --jq '.[] | "\(.path):\(.line // .original_line // "?") @\(.user.login): \(.body)"'
gh api "repos/$OWNER/$REPO/issues/7/comments?per_page=100" \
  --jq '.[] | "@\(.user.login): \(.body)"'

# Changed files and raw diff
gh api "repos/$OWNER/$REPO/pulls/7/files?per_page=100" \
  --jq '.[] | "\(.status) \(.filename) (+\(.additions)/-\(.deletions))"'
gh api "repos/$OWNER/$REPO/pulls/7" -H 'Accept: application/vnd.github.diff'
```

### Review

```bash
# Submit a review as the bot (COMMENT or REQUEST_CHANGES; APPROVE as appropriate)
gh api "repos/$OWNER/$REPO/pulls/7/reviews" \
  -f event=COMMENT \
  -f body="Left two inline notes."

# Inline review comment on a diff line
gh api "repos/$OWNER/$REPO/pulls/7/comments" \
  -f path=src/checkout.py -F line=42 \
  -F side=RIGHT \
  -f body="This lock file is stale if the previous run crashed."

# Ask the user (or another collaborator) for review
gh api -X POST "repos/$OWNER/$REPO/pulls/7/requested_reviewers" \
  -f 'reviewers[]=octocat'
```

### CI checks

Capture the PR head SHA before inspecting CI.

```bash
SHA=$(gh api "repos/$OWNER/$REPO/pulls/7" --jq '.head.sha') &&
  gh api "repos/$OWNER/$REPO/commits/$SHA/check-runs?per_page=100" \
    --jq '.check_runs[] | {name, status, conclusion}' &&
  gh api "repos/$OWNER/$REPO/commits/$SHA/status" --jq '{state, total_count}'
```

### Merging is not available

`PUT .../pulls/7/merge` is denied by the sandbox even if the token could perform it. When the PR
is ready, say so and leave the merge to the user.

## Git Authentication

The sandbox proxy handles GitHub authentication automatically by injecting credentials for HTTPS
Git operations. You do **not** need to run `gh auth login` or configure Git credentials inside the
sandbox — the proxy takes care of it transparently.

**Important**: `gh auth status` will show "not logged in" inside the sandbox. This is expected and
does **not** mean Git operations will fail. The proxy injects credentials at the network level,
independently of the `gh` CLI auth state.

**Do NOT tell the user to push from their local terminal.** Git push should work directly from
inside the sandbox when credentials are properly configured — to the bot's fork.

### If `git push` fails with authentication errors

If `git push` fails with `fatal: could not read Username for 'https://github.com'`, it means the
user has not yet configured the bot's token as a sandbox secret on the host. Tell the user to run
the following command on their host:

For an existing sandbox (takes effect immediately):
```bash
sbx secret set github --sandbox <sandbox-name> -t "<bot-account-token>"
```

Or globally for all future sandboxes (requires sandbox recreate):
```bash
sbx secret set github -t "<bot-account-token>"
```

**Finding the sandbox name**: substitute `<sandbox-name>` with the value of `$SANDBOX_NAME`
inside the sandbox (also available as `hostname`, or as the deprecated `$SANDBOX_VM_ID`). Do
**not** guess from the current branch, worktree path, or working directory — those are unrelated
to the sandbox name and a wrong name will silently set a secret on a non-existent sandbox.

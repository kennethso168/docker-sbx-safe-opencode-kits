#!/usr/bin/env bats
# Tests for .github/scripts/select-kits. Each test gets a fresh throwaway
# git repository with kits alpha/beta/gamma and a dummy workflow file; the
# environment inputs (EVENT, PR_BASE, PUSH_BEFORE, HEAD_SHA) are set per
# scenario from real git command output.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../../.github/scripts/select-kits"
  REPO="$BATS_TEST_TMPDIR/repo"
  git init -q -b main "$REPO"
  cd "$REPO"
  git config user.email test@example.com
  git config user.name Test
  git config commit.gpgsign false

  mkdir -p .github/workflows kits/alpha kits/beta kits/gamma
  echo 'name: dummy workflow' > .github/workflows/publish-kit.yaml
  echo 'name: alpha' > kits/alpha/alpha.yaml
  echo 'name: beta' > kits/beta/beta.yaml
  echo 'name: gamma' > kits/gamma/gamma.yaml
  git add -A && git commit -qm init
  BASE=$(git rev-parse HEAD)

  GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github_output"
  : > "$GITHUB_OUTPUT"

  # Defaults, overridden per scenario.
  EVENT=pull_request
  PR_BASE=$BASE
  HEAD_SHA=$BASE
  PUSH_BEFORE=
}

# Create or modify <path> and commit it, advancing HEAD_SHA.
add_change() {
  mkdir -p "$(dirname "$1")"
  echo "changed $1 $RANDOM$RANDOM" > "$1"
  git add -A
  git commit -qm "change $1"
  HEAD_SHA=$(git rev-parse HEAD)
}

run_select() {
  run env EVENT="$EVENT" PR_BASE="${PR_BASE:-}" PUSH_BEFORE="${PUSH_BEFORE:-}" \
    HEAD_SHA="$HEAD_SHA" GITHUB_OUTPUT="$GITHUB_OUTPUT" \
    "$SCRIPT" "${1:-kits}" "${2:-.github/workflows/publish-kit.yaml}"
}

out() { grep "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-; }

# The workflow runs the step once, but a test may invoke the script twice;
# truncate between runs so out() sees a single value.
reset_output() { : > "$GITHUB_OUTPUT"; }

matrix_names() { out matrix | jq -r '[.include[].name] | join(" ")'; }

# Assert: exit 0, selected kit names (sorted, space-separated), and count
# agreeing with both the expected names and the matrix length.
assert_selection() {
  if [ "$status" -ne 0 ]; then
    echo "expected exit 0, got $status"
    echo "output: $output"
    return 1
  fi
  if [ "$(matrix_names)" != "$*" ]; then
    echo "expected kits [$*], got [$(matrix_names)]"
    return 1
  fi
  if [ "$(out count)" != "$#" ] || [ "$(out matrix | jq '.include | length')" != "$#" ]; then
    echo "expected count $#, got count=$(out count) matrix_len=$(out matrix | jq '.include | length')"
    return 1
  fi
}

# --- Group A: event routing -------------------------------------------------

@test 'workflow_dispatch selects every kit' {
  EVENT=workflow_dispatch run_select
  assert_selection alpha beta gamma
}

@test 'workflow_dispatch with an empty kits dir yields an empty matrix' {
  rm -rf kits/*
  EVENT=workflow_dispatch run_select
  assert_selection
  [ "$(out matrix)" = '{"include":[]}' ]
}

@test 'unknown event selects every kit' {
  EVENT=merge_group run_select
  assert_selection alpha beta gamma
}

# --- Group B: pull_request ----------------------------------------------------

@test 'pr selects the single changed kit' {
  add_change kits/beta/beta.yaml
  run_select
  assert_selection beta
}

@test 'pr selects multiple changed kits in sorted order' {
  add_change kits/gamma/gamma.yaml
  add_change kits/alpha/alpha.yaml
  run_select
  assert_selection alpha gamma
}

@test 'nested path maps to its top-level kit' {
  add_change kits/alpha/deep/nested/file.txt
  run_select
  assert_selection alpha
}

@test 'workflow file change selects every kit' {
  add_change .github/workflows/publish-kit.yaml
  run_select
  assert_selection alpha beta gamma
}

@test 'workflow rule wins over a partial kit change' {
  add_change kits/alpha/alpha.yaml
  add_change .github/workflows/publish-kit.yaml
  run_select
  assert_selection alpha beta gamma
}

@test 'changes outside kits yield nothing' {
  add_change docs/x.md
  run_select
  assert_selection
  [ "$(out matrix)" = '{"include":[]}' ]
}

@test 'loose file directly under kits/ is ignored' {
  add_change kits/notes.md
  # The file does appear in the diff; the ignore is the script's doing.
  run git diff --name-only "$PR_BASE" "$HEAD_SHA"
  [ "$status" -eq 0 ]
  [ "$(grep -cxF kits/notes.md <<< "$output")" -eq 1 ]
  run_select
  assert_selection
}

@test 'deleted kit is filtered out' {
  git rm -qr kits/alpha
  echo touch >> kits/beta/beta.yaml
  git add -A && git commit -qm 'remove alpha, touch beta'
  HEAD_SHA=$(git rev-parse HEAD)
  # alpha appears in the diff but no longer exists: only beta is built.
  run_select
  assert_selection beta
}

@test 'renamed kit: old name out, new name in' {
  git mv kits/alpha kits/delta
  echo touch >> kits/beta/beta.yaml
  git add -A && git commit -qm 'rename alpha to delta and touch beta'
  HEAD_SHA=$(git rev-parse HEAD)
  run_select
  assert_selection beta delta
}

@test 'empty diff (HEAD_SHA == PR_BASE) is an empty selection' {
  run_select
  assert_selection
  [ "$(out matrix)" = '{"include":[]}' ]
}

@test 'matrix entry shape: name, descriptor and context paths' {
  add_change kits/beta/beta.yaml
  run_select
  assert_selection beta
  out matrix | jq -e '.include[0] |
    (.name == "beta" and .descriptor == "kits/beta/beta.yaml" and .context == "kits/beta")' > /dev/null
}

# --- Group C: push -------------------------------------------------------------

@test 'push diffs only the pushed commits' {
  add_change kits/alpha/alpha.yaml
  PUSH_BEFORE=$HEAD_SHA # branch tip before this push
  add_change kits/beta/beta.yaml
  EVENT=push run_select
  assert_selection beta
}

@test 'push: workflow change selects every kit' {
  add_change kits/alpha/alpha.yaml
  PUSH_BEFORE=$HEAD_SHA
  add_change .github/workflows/publish-kit.yaml
  EVENT=push run_select
  assert_selection alpha beta gamma
}

@test 'new branch push (zero PUSH_BEFORE) rebuilds all' {
  add_change kits/beta/beta.yaml
  PUSH_BEFORE=0000000000000000000000000000000000000000
  EVENT=push run_select
  assert_selection alpha beta gamma
}

@test 'force push / unreachable base rebuilds all' {
  # A 40-hex id with no commit object: `cat-file -e "<id>^{commit}"` fails,
  # simulating a force-pushed history that a fresh CI checkout cannot see.
  # (A real local force push keeps the old commit in .git, so an absent
  # object is the faithful simulation.)
  add_change kits/beta/beta.yaml
  PUSH_BEFORE=$(git hash-object -w --stdin <<< 'not-a-commit')
  EVENT=push run_select
  assert_selection alpha beta gamma
}

@test 'push with before == after selects nothing' {
  add_change kits/beta/beta.yaml
  PUSH_BEFORE=$HEAD_SHA
  EVENT=push run_select
  assert_selection
}

# --- Group D: parameterization and robustness ---------------------------------

@test 'custom kits dir: selection and descriptor/context paths' {
  mkdir -p plugins/delta plugins/zeta
  echo 'name: delta' > plugins/delta/delta.yaml
  echo 'name: zeta' > plugins/zeta/zeta.yaml
  git add -A && git commit -qm 'add plugins root'
  HEAD_SHA=$(git rev-parse HEAD)

  EVENT=workflow_dispatch run_select plugins
  assert_selection delta zeta
  out matrix | jq -e '.include[] | select(.name == "delta") |
    (.descriptor == "plugins/delta/delta.yaml" and .context == "plugins/delta")' > /dev/null

  # A pull_request range that only touches plugins/delta selects delta,
  # proving the kits/ dirs are not picked up from the other root.
  reset_output
  PR_BASE=$HEAD_SHA
  add_change plugins/delta/delta.yaml
  EVENT=pull_request run_select plugins
  assert_selection delta
}

@test 'trailing slash in the kits-dir argument is tolerated' {
  add_change kits/beta/beta.yaml
  run_select "kits/"
  assert_selection beta
  [[ "$(out matrix)" == *'"descriptor":"kits/beta/beta.yaml"'* ]]
}

@test 'custom workflow path argument' {
  mkdir -p .ci
  echo 'pipeline' > .ci/pipeline.yaml
  git add -A && git commit -qm 'add .ci/pipeline.yaml'
  HEAD_SHA=$(git rev-parse HEAD)

  # With .ci/pipeline.yaml configured as the shared pipeline: rebuild all.
  run_select kits .ci/pipeline.yaml
  assert_selection alpha beta gamma

  # With the (now stray) default path configured: the change selects nothing.
  reset_output
  run_select kits .github/workflows/publish-kit.yaml
  assert_selection
}

@test 'kit names with regex metacharacters' {
  mkdir -p 'kits/net+tls' 'kits/a.b'
  echo x > 'kits/net+tls/net+tls.yaml'
  echo x > 'kits/a.b/a.b.yaml'
  git add -A && git commit -qm 'add kits with regex chars in the name'
  HEAD_SHA=$(git rev-parse HEAD)
  run_select
  assert_selection a.b net+tls
}

@test 'missing argument fails with usage' {
  run env EVENT=workflow_dispatch GITHUB_OUTPUT="$GITHUB_OUTPUT" "$SCRIPT" kits
  [ "$status" -ne 0 ]
  [[ "$output" == *usage* ]]
}

@test 'missing GITHUB_OUTPUT fails' {
  run env -u GITHUB_OUTPUT EVENT=workflow_dispatch \
    "$SCRIPT" kits .github/workflows/publish-kit.yaml
  [ "$status" -ne 0 ]
  [[ "$output" == *GITHUB_OUTPUT* ]]
}

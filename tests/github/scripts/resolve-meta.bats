#!/usr/bin/env bats
# Tests for .github/scripts/resolve-meta. No git fixture is needed: the
# script only reads the descriptor/package.json files and queries ghcr,
# which is replaced by the LIST_TAGS stub.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../../.github/scripts/resolve-meta"
  ROOT="$BATS_TEST_TMPDIR"
  cd "$ROOT"
  mkdir -p kits/demo kits/opencode

  cat > kits/opencode/opencode.yaml <<'EOF'
version: "2.5.1-${{ kit.args.revision }}"
provides:
  - opencode@2.5.1
EOF
  printf '{"dependencies":{"@opencode/cli":"2.5.1"}}\n' > kits/opencode/package.json

  # ghcr seam: prints the tag list from $LIST_TAGS_TAGS, fails when
  # $LIST_TAGS_FAIL is set, and records its repo_path argument.
  LIST_TAGS="$ROOT/list_tags"
  cat > "$LIST_TAGS" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$LIST_TAGS_CALLS"
[ -n "${LIST_TAGS_FAIL:-}" ] && exit 1
if [ -n "${LIST_TAGS_TAGS:-}" ]; then cat "$LIST_TAGS_TAGS"; fi
exit 0
EOF
  chmod +x "$LIST_TAGS"
  LIST_TAGS_CALLS="$ROOT/list_tags_calls"

  GITHUB_OUTPUT="$ROOT/github_output"
  : > "$GITHUB_OUTPUT"

  # Defaults, overridden per scenario.
  EVENT=pull_request
  REF=refs/heads/main
  NAME=demo
}

# Write the demo descriptor from stdin.
demo_descriptor() { cat > kits/demo/demo.yaml; }

# Stub returns these tags (one per line) on list_tags calls.
stub_tags() {
  LIST_TAGS_TAGS="$ROOT/stub_tags"
  if [ "$#" -gt 0 ]; then printf '%s\n' "$@" > "$LIST_TAGS_TAGS"; else : > "$LIST_TAGS_TAGS"; fi
}

run_meta() {
  run env EVENT="$EVENT" REF="$REF" NAME="$NAME" \
    REGISTRY="${REGISTRY:-registry.test}" \
    GITHUB_REPOSITORY_OWNER="${OWNER:-TestOwner}" \
    LIST_TAGS="$LIST_TAGS" LIST_TAGS_CALLS="$LIST_TAGS_CALLS" \
    LIST_TAGS_TAGS="${LIST_TAGS_TAGS:-}" LIST_TAGS_FAIL="${LIST_TAGS_FAIL:-}" \
    GITHUB_OUTPUT="$GITHUB_OUTPUT" \
    "$SCRIPT" kits "kits/$NAME/$NAME.yaml"
}

meta_out() { grep "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-; }

assert_meta() { # assert_meta <key> <expected>
  local got
  got=$(meta_out "$1")
  if [ "$got" != "$2" ]; then
    echo "expected $1=$2, got $1=$got"
    return 1
  fi
}

# --- Group A: publish gating --------------------------------------------------

@test 'pull_request: build only, no registry access' {
  demo_descriptor <<< 'version: "1.2.3"'
  run_meta
  [ "$status" -eq 0 ]
  assert_meta publish false
  assert_meta tags registry.test/testowner/demo:ci-build
  assert_meta primary registry.test/testowner/demo:ci-build
  assert_meta revision ""
  [ ! -e "$LIST_TAGS_CALLS" ]
}

@test 'push to main: publishes' {
  demo_descriptor <<< 'version: "1.2.3"'
  stub_tags
  EVENT=push run_meta
  [ "$status" -eq 0 ]
  assert_meta publish true
  [ "$(cat "$LIST_TAGS_CALLS")" = "testowner/demo" ]
}

@test 'workflow_dispatch on main: publishes' {
  demo_descriptor <<< 'version: "1.2.3"'
  stub_tags
  EVENT=workflow_dispatch run_meta
  [ "$status" -eq 0 ]
  assert_meta publish true
}

@test 'workflow_dispatch on another branch: build only' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=workflow_dispatch REF=refs/heads/topic run_meta
  [ "$status" -eq 0 ]
  assert_meta publish false
  [ ! -e "$LIST_TAGS_CALLS" ]
}

@test 'push to another branch: build only' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=push REF=refs/heads/topic run_meta
  [ "$status" -eq 0 ]
  assert_meta publish false
}

@test 'pull_request against main ref: event wins over ref' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=pull_request REF=refs/heads/main run_meta
  [ "$status" -eq 0 ]
  assert_meta publish false
}

# --- Group B: image coordinates -------------------------------------------------

@test 'owner is lowercased for ghcr' {
  demo_descriptor <<< 'version: "1.2.3"'
  OWNER=MixedCase run_meta
  [ "$status" -eq 0 ]
  assert_meta tags registry.test/mixedcase/demo:ci-build
}

@test 'REGISTRY defaults to ghcr.io when unset' {
  demo_descriptor <<< 'version: "1.2.3"'
  run env EVENT=pull_request REF=refs/heads/main NAME=demo \
    GITHUB_REPOSITORY_OWNER=testowner \
    LIST_TAGS="$LIST_TAGS" LIST_TAGS_CALLS="$LIST_TAGS_CALLS" \
    GITHUB_OUTPUT="$GITHUB_OUTPUT" \
    "$SCRIPT" kits kits/demo/demo.yaml
  [ "$status" -eq 0 ]
  [ "$(grep '^tags=' "$GITHUB_OUTPUT" | cut -d= -f2-)" = "ghcr.io/testowner/demo:ci-build" ]
}

# --- Group C: version parsing ----------------------------------------------------

@test 'missing version: fails' {
  demo_descriptor <<< 'kind: workload'
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing version"* ]]
}

@test 'empty version fails as missing' {
  demo_descriptor <<< 'version: ""'
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing version"* ]]
}

@test 'quoted version is parsed' {
  demo_descriptor <<< 'version: "1.2.3"'
  run_meta
  [ "$status" -eq 0 ]
  assert_meta version 1.2.3
}

@test 'unquoted version is accepted' {
  demo_descriptor <<< 'version: 1.2.3'
  run_meta
  [ "$status" -eq 0 ]
  assert_meta version 1.2.3
}

@test 'whitespace around the version is trimmed' {
  printf 'version:   "1.2.3"  \n' > kits/demo/demo.yaml
  run_meta
  [ "$status" -eq 0 ]
  assert_meta version 1.2.3
}

@test 'first version: line wins' {
  printf 'version: "1.2.3"\nversion: "9.9.9"\n' > kits/demo/demo.yaml
  run_meta
  [ "$status" -eq 0 ]
  assert_meta version 1.2.3
}

# --- Group D: non-opencode kit rules ----------------------------------------------

@test 'non-semver versions are rejected' {
  for bad in 1.2 1.2.3-rc1 v1.2.3 1.2.3.4; do
    demo_descriptor <<< "version: \"$bad\""
    : > "$GITHUB_OUTPUT"
    run_meta
    [ "$status" -ne 0 ] || { echo "version $bad should fail"; false; }
    [[ "$output" == *"not a plain semver"* ]] || { echo "version $bad: $output"; false; }
  done
}

@test 'provides matching the version passes' {
  printf 'version: "1.2.3"\nprovides:\n  - demo@1.2.3\n' > kits/demo/demo.yaml
  run_meta
  [ "$status" -eq 0 ]
}

@test 'provides differing from the version fails' {
  printf 'version: "1.2.3"\nprovides:\n  - demo@1.2.4\n' > kits/demo/demo.yaml
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"must match"* ]]
}

@test 'no provides block skips the consistency check' {
  demo_descriptor <<< 'version: "1.2.3"'
  run_meta
  [ "$status" -eq 0 ]
}

@test 'provides entry without a version is treated as absent' {
  printf 'version: "1.2.3"\nprovides:\n  - demo\n' > kits/demo/demo.yaml
  run_meta
  [ "$status" -eq 0 ]
}

@test 'publish refuses a version that is already published' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=push
  stub_tags 1.2.2 1.2.3
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"already published"* ]]
}

@test 'collision check is full-line: near-miss tags pass' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=push
  stub_tags 1.2.2 1.2.30 x1.2.3
  run_meta
  [ "$status" -eq 0 ]
  assert_meta tags registry.test/testowner/demo:1.2.3,registry.test/testowner/demo:latest
  assert_meta primary registry.test/testowner/demo:1.2.3
}

@test 'failing tag read is treated as nothing published' {
  demo_descriptor <<< 'version: "1.2.3"'
  EVENT=push LIST_TAGS_FAIL=1 run_meta
  [ "$status" -eq 0 ]
  assert_meta publish true
  assert_meta tags registry.test/testowner/demo:1.2.3,registry.test/testowner/demo:latest
}

# --- Group E: opencode kit -----------------------------------------------------------

@test 'opencode pull_request passes checks and builds only' {
  NAME=opencode
  run_meta
  [ "$status" -eq 0 ]
  assert_meta publish false
  assert_meta tags registry.test/testowner/opencode:ci-build
  assert_meta revision ""
  [ ! -e "$LIST_TAGS_CALLS" ]
  # The version output is the raw descriptor template on non-publish runs.
  [[ "$(meta_out version)" == *'kit.args.revision'* ]]
}

@test 'opencode: descriptor base must match package.json' {
  NAME=opencode
  sed -i 's/2\.5\.1-/2.5.0-/' kits/opencode/opencode.yaml
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"must lead with"* ]]
}

@test 'opencode: provides must match package.json' {
  NAME=opencode
  sed -i 's/opencode@2\.5\.1/opencode@2.5.0/' kits/opencode/opencode.yaml
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not match package.json"* ]]
}

@test 'opencode: missing package.json fails with an explicit error' {
  NAME=opencode
  rm kits/opencode/package.json
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"package.json not found"* ]]
}

@test 'opencode: missing dependency key fails with an explicit error' {
  NAME=opencode
  printf '{}\n' > kits/opencode/package.json
  run_meta
  [ "$status" -ne 0 ]
  [[ "$output" == *"@opencode/cli"* ]]
}

@test 'opencode publish assigns r0 and a valid tag (bug-fix regression)' {
  NAME=opencode
  EVENT=push
  stub_tags
  run_meta
  [ "$status" -eq 0 ]
  assert_meta revision r0
  assert_meta version 2.5.1-r0
  assert_meta tags registry.test/testowner/opencode:2.5.1-r0,registry.test/testowner/opencode:latest
  assert_meta primary registry.test/testowner/opencode:2.5.1-r0
  # The published tag must never contain the raw descriptor template.
  [[ "$(meta_out tags)" != *'${{'* ]]
  [[ "$(meta_out tags)" != *'kit.args'* ]]
}

@test 'opencode revision scan takes the next free number of the same base' {
  NAME=opencode
  EVENT=push
  stub_tags 2.5.1-r0 2.5.1-r3 latest 2.4.0-r9 2.5.1-x1 2.5.1-r7x 2.5.1-beta
  run_meta
  [ "$status" -eq 0 ]
  assert_meta revision r4
  assert_meta version 2.5.1-r4
}

@test 'opencode version bump restarts the revision at r0' {
  # Fixture at 2.5.1 while the registry only carries the previous OpenCode
  # version's tags: the counter does not carry over from 2.5.0-r1 and the
  # tag is assembled from the new base.
  NAME=opencode
  EVENT=push
  stub_tags 2.5.0-r0 2.5.0-r1 latest
  run_meta
  [ "$status" -eq 0 ]
  assert_meta revision r0
  assert_meta version 2.5.1-r0
  assert_meta tags registry.test/testowner/opencode:2.5.1-r0,registry.test/testowner/opencode:latest
}

@test 'opencode revision comparison is decimal, not octal' {
  NAME=opencode
  EVENT=push
  stub_tags 2.5.1-r08
  run_meta
  [ "$status" -eq 0 ]
  assert_meta revision r9
}

@test 'opencode first publish when tag read fails' {
  NAME=opencode EVENT=push LIST_TAGS_FAIL=1
  run_meta
  [ "$status" -eq 0 ]
  assert_meta revision r0
}

# --- Group F: outputs and robustness ---------------------------------------------

@test 'all output keys appear exactly once on a publish run' {
  NAME=opencode
  EVENT=push
  stub_tags
  run_meta
  [ "$status" -eq 0 ]
  for key in publish tags primary revision version; do
    [ "$(grep -c "^$key=" "$GITHUB_OUTPUT")" -eq 1 ]
  done
  [[ "$(meta_out tags)" != *" "* ]]
}

@test 'missing argument fails with usage' {
  run env EVENT=pull_request REF=refs/heads/main NAME=demo \
    GITHUB_REPOSITORY_OWNER=testowner GITHUB_OUTPUT="$GITHUB_OUTPUT" \
    "$SCRIPT" kits
  [ "$status" -ne 0 ]
  [[ "$output" == *usage* ]]
}

@test 'missing GITHUB_OUTPUT fails' {
  run env -u GITHUB_OUTPUT EVENT=pull_request REF=refs/heads/main NAME=demo \
    GITHUB_REPOSITORY_OWNER=testowner \
    "$SCRIPT" kits kits/demo/demo.yaml
  [ "$status" -ne 0 ]
  [[ "$output" == *GITHUB_OUTPUT* ]]
}

# syntax=docker/dockerfile:1
#
# shellcheck and bats at the versions the GitHub Actions `ubuntu-latest`
# runner image reports, as a self-contained overlay. Both tools come from
# their official images, pinned by tag; the pins are the version authority
# (bumping means editing the FROM tags, this comment and the descriptor's
# provides together). The final stage is `FROM scratch`, so only the
# overlay lands on a workload — nothing from the source images travels.
#
# Parity target: a lint or test suite that passes in CI on `ubuntu-latest`
# sees the same shellcheck and bats here. Check the runner image's
# installed-software file before you bump these pins; moving them off that
# pair is what the plain bash-lint-and-test-pkgs kit is for.
#
# The shellcheck image is effectively binary-only (no shell) and holds the
# statically linked binary at /bin/shellcheck.
FROM koalaman/shellcheck:v0.11.0 AS shellcheck

# bats: the official image keeps the repo tree at /opt/bats and installs
# the bats-support/bats-assert/bats-file/bats-detik helper libraries at
# /usr/lib/bats. bin/bats resolves BATS_ROOT from its own realpath and
# execs $BATS_ROOT/libexec/bats-core/bats, so copying bin/bats plus the
# libexec/ and lib/ trees under one prefix (/usr/local) needs no symlink;
# libexec/bats-core/bats defaults BATS_LIB_PATH to /usr/lib/bats, so the
# helper libraries load without any environment (which matters: a mixin's
# image-config env is ignored by composition).
FROM bats/bats:1.13.0 AS bats

# The overlay: shellcheck's static binary, the bats tree under /usr/local,
# and the helper libraries at the default BATS_LIB_PATH. The only runtime
# requirement is bash >= 3.2 — the platform floor every base carries.
# `bats -j`/--parallel additionally needs GNU parallel, deliberately not
# shipped here: it is a Perl script (the base is not guaranteed to have
# perl) under GPLv3. Sequential suite runs work on any base.
FROM scratch
COPY --from=shellcheck /bin/shellcheck /usr/local/bin/shellcheck
COPY --from=bats /opt/bats/bin/bats /usr/local/bin/bats
COPY --from=bats /opt/bats/libexec /usr/local/libexec
COPY --from=bats /opt/bats/lib /usr/local/lib
COPY --from=bats /usr/lib/bats /usr/lib/bats

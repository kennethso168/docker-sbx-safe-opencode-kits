# syntax=docker/sandbox-kit:3
#
# shellcheck and bats as a self-contained overlay. Both tools come from
# their official images, pinned by tag; the pins are the version authority
# (bumping means editing the FROM tags and the descriptor's provides
# together) and the RUN checks below fail the build when a moved tag stops
# matching the pinned provide. The final stage is `FROM scratch`, so only
# the overlay lands on a workload — nothing from the source images travels.
#
# shellcheck: the source image is effectively binary-only (no shell), so
# the version check runs in a throwaway alpine stage instead — the binary
# is statically linked and runs there untouched. Its version line reads
# "version: 0.12.0" (no leading "v").
FROM koalaman/shellcheck:v0.12.0 AS shellcheck

FROM alpine:3.22 AS shellcheck-verify
COPY --from=shellcheck /bin/shellcheck /usr/local/bin/shellcheck
RUN shellcheck --version | grep -qF 'version: 0.12.0'

# bats: the official image keeps the repo tree at /opt/bats and installs
# the bats-support/bats-assert/bats-file/bats-detik helper libraries at
# /usr/lib/bats. bin/bats resolves BATS_ROOT from its own realpath and
# execs $BATS_ROOT/libexec/bats-core/bats, so copying bin/bats plus the
# libexec/ and lib/ trees under one prefix (/usr/local) needs no symlink;
# libexec/bats-core/bats defaults BATS_LIB_PATH to /usr/lib/bats, so the
# helper libraries load without any environment (which matters: a mixin's
# image-config env is ignored by composition).
FROM bats/bats:1.14.0 AS bats-verify
RUN /opt/bats/bin/bats --version | grep -qF 'Bats 1.14.0'

# The overlay: shellcheck's static binary, the bats tree under /usr/local,
# and the helper libraries at the default BATS_LIB_PATH. The only runtime
# requirement is bash >= 3.2 — the platform floor every base carries.
# `bats -j`/--parallel additionally needs GNU parallel, deliberately not
# shipped here: it is a Perl script (the base is not guaranteed to have
# perl) under GPLv3. Sequential suite runs work on any base.
FROM scratch
COPY --from=shellcheck-verify /usr/local/bin/shellcheck /usr/local/bin/shellcheck
COPY --from=bats-verify /opt/bats/bin/bats /usr/local/bin/bats
COPY --from=bats-verify /opt/bats/libexec /usr/local/libexec
COPY --from=bats-verify /opt/bats/lib /usr/local/lib
COPY --from=bats-verify /usr/lib/bats /usr/lib/bats

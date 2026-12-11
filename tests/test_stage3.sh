#!/usr/bin/env bash
#
# SPDX-FileCopyrightText: Björn Busse <bj.rn@baerlin.eu>
# SPDX-License-Identifier: BSD-3-Clause
#

ENGINE="${ENGINE:-podman}"
STAGE3_IMAGE="${STAGE3_IMAGE:-gentoo-stage3:local}"
ROOTFS_IMAGE="${ROOTFS_IMAGE:-gentoo-stage3-rootfs:test}"

WORK=""

in_rootfs() {
    "${ENGINE}" run --rm "${ROOTFS_IMAGE}" /bin/bash -c "${1}"
}

empty_or_absent() {
    in_rootfs "test -z \"\$(find '${1}' -mindepth 1 -print -quit 2>/dev/null)\""
}

# The image holds only /stage3.tar.xz, so it is imported as its own image to
# run what is inside. It has no command, create needs one but never runs it
setup_suite() {
    if ! "${ENGINE}" image inspect "${STAGE3_IMAGE}" >/dev/null 2>&1; then
        fail "Image not found: ${STAGE3_IMAGE} (set STAGE3_IMAGE to override)"
    fi

    WORK="$(mktemp -d)"
    local cid
    cid="$("${ENGINE}" create "${STAGE3_IMAGE}" none)"
    "${ENGINE}" cp "${cid}:/stage3.tar.xz" "${WORK}/stage3.tar.xz"
    "${ENGINE}" rm "${cid}" >/dev/null
    "${ENGINE}" import --quiet "${WORK}/stage3.tar.xz" "${ROOTFS_IMAGE}" >/dev/null
}

test_bash_runs() {
    in_rootfs 'exit 0' || fail "bash did not run in the stage3"
}

test_emerge_reports_version() {
    in_rootfs 'emerge --version >/dev/null' || fail "emerge --version failed in the stage3"
}

test_gentoo_release_present() {
    in_rootfs 'test -s /etc/gentoo-release' || fail "/etc/gentoo-release missing or empty"
}

test_etc_portage_present() {
    in_rootfs 'test -d /etc/portage' || fail "/etc/portage missing"
}

test_no_portage_tree() {
    empty_or_absent /var/db/repos/gentoo || fail "the portage tree is in the stage3"
}

test_no_distfiles() {
    empty_or_absent /var/cache/distfiles || fail "distfiles left in the stage3"
}

test_no_build_tmpfiles() {
    empty_or_absent /var/tmp/portage || fail "portage build temp files left in the stage3"
}

teardown_suite() {
    "${ENGINE}" rmi -f "${ROOTFS_IMAGE}" >/dev/null 2>&1
    [ -n "${WORK}" ] && rm -rf "${WORK}"
}

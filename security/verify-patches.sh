#!/bin/sh
# Check the php5 backport patches in this directory against the exact php5
# source they are written for - no docker and no compile needed.
#
#   ./verify-patches.sh [workdir]        (default: a fresh mktemp -d)
#   CACHE=/path/to/tarballs ./verify-patches.sh
#
# It replays what the build-php56 stage of the Dockerfile does to the source:
# unpack the pinned Debian jessie source, apply the official debian series,
# then apply every patch of this directory in security/series order. Then it
# greps the fixed code to make sure each patch actually landed, and checks that
# no patch unbalances the braces of the file it edits.
#
# Exit status: 0 = every patch applies with zero fuzz and every marker is there.
set -eu

SEC=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WORK=${1:-$(mktemp -d)}
POOL=http://archive.debian.org/debian-security/pool/updates/main/p/php5
PV=5.6.40+dfsg
RV=0+deb8u12
ORIG=php5_${PV}.orig.tar.gz
DEBIAN=php5_${PV}-${RV}.debian.tar.xz

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "  ok: $*"; }

# the sha256 pins of the two archives the Dockerfile unpacks (the .dsc is not
# needed here: it is not what the patches are applied to)
check_pins() {
	sha256sum -c - <<EOF
1ffdf771591b6afdff5c3b2b22febe6043f92bc67bb6f8e4629183127819345d  $ORIG
4ad44b74eb76b077c3f44b81266cc5b1cb47d138b0af70c1a2b57afbce02aafa  $DEBIAN
EOF
}

[ -e "$SEC/series" ] || fail "security/series is missing"
mkdir -p "$WORK/dl"
WORK=$(CDPATH= cd -- "$WORK" && pwd)

# ---------------------------------------------------------------- sources
cd "$WORK/dl"
for f in "$ORIG" "$DEBIAN"; do
	[ -s "${CACHE:-}/$f" ] && cp "${CACHE}/$f" .
	[ -s "$f" ] || curl -fsS -O "$POOL/$f"
done
check_pins >/dev/null || fail "sha256 mismatch on the php5 source"
ok "php5 $PV-$RV source verified by sha256"

# ------------------------------------------------- unpack + debian series
cd "$WORK"
rm -rf src && mkdir src
tar xf dl/"$ORIG" -C src
mv "src/php-5.6.40" src/php5-$PV 2>/dev/null || mv src/php5-5.6.40 "src/php5-$PV"
tar xf dl/"$DEBIAN" -C "src/php5-$PV"
SRC="$WORK/src/php5-$PV"

cd "$SRC"
n=0
while read -r p; do
	case "$p" in ''|'#'*) continue ;; esac
	p=${p%% *}
	if patch -p1 -t --fuzz=0 -s < debian/patches/"$p" >/dev/null 2>&1; then
		n=$((n+1))
	else
		fail "the official debian patch $p does not apply (series drift)"
	fi
done < debian/patches/series
ok "official debian series applied with --fuzz=0 ($n patches)"

# ------------------------------------------------------ our backports
# The brace balance of every file a patch touches must not change: a crude
# guard against a hunk that opens or closes a block it should not touch.
balance() {
	tr -cd '{}' < "$1" | awk '{ for (i = 1; i <= length($0); i++) n += (substr($0, i, 1) == "{") ? 1 : -1 } END { print n + 0 }'
}

BAL="$WORK/.balance"
for p in $(grep -v '^#' "$SEC/series" | tr -d ' \t'); do
	[ -s "$SEC/$p" ] || fail "$p is listed in series but missing"

	: > "$BAL"
	for f in $(grep '^++ b/' "$SEC/$p" | sed 's|^++ b/||'); do
		[ -f "$SRC/$f" ] || fail "$p touches $f, which does not exist"
		printf '%s %s\n' "$f" "$(balance "$SRC/$f")" >> "$BAL"
	done

	patch -p1 -t --fuzz=0 --forward -s < "$SEC/$p" >/dev/null 2>&1 \
		|| fail "$p does not apply with --fuzz=0 to the php5 source above"

	while read -r f b; do
		n=$(balance "$SRC/$f")
		[ "$n" = "$b" ] || fail "$p changes the brace balance of $f ($b -> $n)"
	done < "$BAL"
	ok "$p applies with --fuzz=0, brace balance unchanged"
done

# ------------------------------------------------------- post-conditions
# every marker is the fixed code itself, so a green run means the fix is in
marker() { # marker <text> <file> [count]
	m=$(grep -cF -- "$1" "$SRC/$2" || true)
	want=${3:-1}
	[ "$m" = "$want" ] || fail "$2: '$1' found $m time(s), expected $want"
	ok "$2: $1"
}
nomarker() {
	if grep -qF -- "$1" "$SRC/$2"; then
		fail "$2: '$1' is still present"
	fi
	ok "$2: '$1' is gone"
}

# CVE-2026-109618 / -109619 (2026-10-21 batch, already shipped)
# 2 x _Exit(1): the OOM path and the heap-corruption path of zend_mm_panic
marker '_Exit(1);' Zend/zend_alloc.c 2
marker 'max_multipart_body_parts' main/main.c
# CVE-2026-115560
marker 'SESSION_CHECK_UPLOAD_PROGRESS_STATE;' ext/session/session.c 4
marker '"0",     ZEND_INI_PERDIR, OnUpdateBool,        rfc1867_enabled' ext/session/session.c
marker 'ps_globals->rfc1867_enabled = 0;' ext/session/session.c
# CVE-2026-126714
marker 'if (ftruncate(data->fd, 0) != 0) {' ext/session/mod_files.c
nomarker 'if (vallen < (int)data->st_size) {' ext/session/mod_files.c
# CVE-2026-128064
marker '!strcasecmp(resource->scheme, "https");' ext/standard/http_fopen_wrapper.c
marker "!strcasecmp(resource->scheme, \"ftps\");" ext/standard/ftp_fopen_wrapper.c
# CVE-2026-128090
marker 'has_pubkey = php_stream_stat_path_ex(pfile, PHP_STREAM_URL_STAT_QUIET, &ssb, NULL) == 0;' ext/phar/util.c
# CVE-2026-129481
marker '_Exit(1);' Zend/zend_API.c 2
# CVE-2026-129496
marker 'error_time_str = php_format_date("d-M-Y H:i:s e", 13, error_time, PG(modules_activated) TSRMLS_CC);' main/main.c
# CVE-2026-129506
marker '} else if (trav->type == XML_DTD_NODE) {' ext/soap/php_xml.c
# CVE-2026-15353
marker 'return i != 0 ? i : 1;' ext/soap/php_encoding.c
# CVE-2026-128988 / -150185
marker 'static zend_bool php_escape_shell_mb_has_syntax' ext/standard/exec.c
marker 'php_mblen(NULL, 0);' ext/standard/exec.c 6
# CVE-2026-150690
marker '#define ZEND_ACCEL_HASH_INDIRECT ((zend_uintptr_t)1)' ext/opcache/zend_accelerator_hash.h
marker 'zend_uintptr_t             *hash_table;' ext/opcache/zend_accelerator_hash.h
marker 'ZEND_ASSERT(data != NULL' ext/opcache/zend_accelerator_hash.c
marker 'zend_accel_hash_entry_data(bucket)' ext/opcache/ZendAccelerator.c 5
marker 'ZCG(include_path_key) = zend_shared_alloc(sizeof(zend_uintptr_t));' ext/opcache/ZendAccelerator.c 3
# CVE-2026-150728
marker 'php_session_valid_key(key) == FAILURE' ext/session/mod_files.c 2
# CVE-2026-151055
marker "Parsing Schema: recursive attribute 'ref' attribute '%s'" ext/soap/php_schema.c
# CVE-2026-151056
marker 'Parsing Schema: nesting level too deep' ext/soap/php_schema.c
# CVE-2026-151070
marker 'return is_gb18030_odd(c) ? 2 : 1;' ext/mysqlnd/mysqlnd_charset.c
# CVE-2026-151083
marker 'while (l && *p) {' ext/mysqlnd/mysqlnd_alloc.c
marker 'SCRAMBLE_LENGTH - SCRAMBLE_LENGTH_323' ext/mysqlnd/mysqlnd_wireprotocol.c 3
# CVE-2026-151113
marker 'static int php_apache_request_interrupted(php_struct *ctx)' sapi/apache2handler/php_apache.h
marker 'PHP_REQUEST_ERROR' sapi/apache2handler/sapi_apache2.c
# CVE-2026-150630
marker 'static int php_apache_resume_bailout(php_struct *ctx)' sapi/apache2handler/php_apache.h
marker 'if (EG(bailout))' sapi/apache2handler/php_apache.h
marker 'ctx->bailout = 0;' sapi/apache2handler/sapi_apache2.c
marker 'void **vm_stack_top = NULL;' sapi/apache2handler/sapi_apache2.c
marker 'vm_stack_top = EG(argument_stack)->top;' sapi/apache2handler/sapi_apache2.c
marker 'EG(argument_stack)->top' sapi/apache2handler/sapi_apache2.c 2

echo
echo "PASS: $(grep -cv '^#' "$SEC/series" | tr -d ' ') backport patches apply clean and all markers are present"
echo "source tree kept in $SRC"
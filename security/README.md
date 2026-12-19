# Security port: CVE-2026-109618 / CVE-2026-109619 (RCE) to php5.6

(batch 2026-10-21; the 2026-11-19 and 2026-12-17 php.net batches are documented in
the sections of the same name further down, and all patches of all three batches
are listed in `series`)

PHP 8.5.12 / 8.4.27 / 8.3.36 / 8.2.35 (2026-10-21) fix two critical unauthenticated RCEs.
PHP <= 8.1 gets no upstream updates; the PHP security team published a minimal source
backport branch for 7.4 (`PHP-7.4-CVE-2026-109618-109619`, commit `712e60f9ed`).
There is no official 5.6 backport - the 5.6 patch here is a manual port of the same fix.

- GHSA-w8hw-w9fx-j79w / CVE-2026-109618 - RCE via OOM corruption: OOM `longjmp()`
  (zend_bailout) out of partially initialized request state, consumed during shutdown.
- GHSA-6wmf-4rv5-p3rp / CVE-2026-109619 - RCE via stale global state: worker-global
  state (exception, error handling, http_globals, SAPI request_info, llists,
  session upload progress) survives request shutdown as a dangling pointer and is
  consumed before the next request initialization.

## Files

- `series` - the php5 backports to apply, one per line, in apply order. Both the
  Dockerfile and `verify-patches.sh` read this file.
- `CVE-2026-109618-109619-php56.patch` - manual port to php5 5.6.40+dfsg-0+deb8u12
  (Debian jessie), generated against the tree with the official debian series applied
  (79 patches on 86 series lines).
- `verify-patches.sh` - replays the whole apply chain against the sha256-pinned
  Debian jessie php5 source and checks the result; see "Verifying without a build".

## Deviations from the upstream backport (C89 build fixes)

The upstream 7.4 backport branch is on the EOL 7.4 line and was never compiled by the
PHP team; it carries two constructs that do not build on jessie (gcc 4.9 / glibc 2.19,
C89):

- `if (!PS(rfc1867_enabled) || true)` in `ext/session/session.c` - `true` is a C99
  macro from `<stdbool.h>`, which 5.6 does not include (it only reaches the translation
  unit transitively through newer glibc headers, so it compiles on modern hosts and
  breaks on jessie: `'true' undeclared`). The patch uses `|| 1` instead.
- `_exit(1)` in `Zend/zend_alloc.c` / `zend_alloc.h` - glibc's `<stdlib.h>` declares
  `_exit` only in XOpen mode (`_XOPEN_SOURCE`); in the default gnu mode only the POSIX
  `_Exit` is declared. The patch uses `_Exit(1)` (identical semantics: immediate
  process termination, no atexit/stdio cleanup). `Zend/zend_alloc.h` also gains
  `#include <stdlib.h>` so the call is declared (the original code relied on an
  implicit declaration of `exit`).

## Source packages (sha256 pinned in the Dockerfile)

- php5 5.6.40+dfsg-0+deb8u12 from the official Debian jessie-security archive
  `http://archive.debian.org/debian-security/pool/updates/main/p/php5/`:
  - `57771203be7b7f8485bcf4e134e2ffffcd93574780d3f9c68a49b79a73c4382e`  `php5_5.6.40+dfsg-0+deb8u12.dsc`
  - `1ffdf771591b6afdff5c3b2b22febe6043f92bc67bb6f8e4629183127819345d`  `php5_5.6.40+dfsg.orig.tar.gz`
  - `4ad44b74eb76b077c3f44b81266cc5b1cb47d138b0af70c1a2b57afbce02aafa`  `php5_5.6.40+dfsg-0+deb8u12.debian.tar.xz`
- The built 5.6 debs are versioned `5.6.40+dfsg-0+deb8u12` - Debian's own version, so
  they replace the stock php5-* packages in base images in place (the php5 extension
  packages pin `php5-common (= 5.6.40+dfsg-0+deb8u12)` strictly).
- The built binaries carry a vendor marker in their version banner (`php -v`):
  `PHP 5.6.40-0+deb8u12+manageservers` (set via `PHP_EXTRA_VERSION` in configure.in).

## Verified (2026-10-21, 2026-10-22)

- 5.6: patch applied to the exact deb source; built with gcc; A/B OOM test:
  unpatched binary - longjmp, request shutdown ran, exit 255; patched binary -
  immediate `_Exit(1)` from the allocator, shutdown never ran, exit 1.
  `max_multipart_body_parts` INI registered (default "-1"). Basic CLI functionality OK.
- 2026-10-22: source switched to the official jessie package (dropped the nmu1 NMU);
  the 5.6 patch applies cleanly on top of the official 86-patch debian series
  (dry-run verified).

## Applying

The multistage Dockerfile in this repo (`Dockerfile`, stage `build-php56`) does this
automatically: the builder stage unpacks the source package with `dpkg-source -x`
(applying the official debian series), then reads `security/series` and for every
entry copies the patch into `debian/patches/`, appends its name to
`debian/patches/series` (so quilt/dpkg-source see a consistent tree) and applies it
with `patch -p1 --forward`. Order matters: the patches are generated against the tree
with the earlier entries applied. Then it runs `dpkg-buildpackage -b`
(nocheck, build-deps unchecked). Building the debs out-of-tree instead (php5 is
format 3.0 quilt):

    # from the unpacked source root, with this directory as security/
    while read -r p; do
        case "$p" in ''|'\#'*) continue ;; esac
        cp "security/$p" debian/patches/
        echo "$p" >> debian/patches/series
        patch -p1 --forward < "debian/patches/$p"
    done < security/series

## Verifying without a build

    ./security/verify-patches.sh [workdir]      # CACHE=/dir/with/tarballs to reuse them

It unpacks the same sha256-pinned jessie php5 source, applies the official debian
series with `--fuzz=0`, then every patch of `series` with `--fuzz=0`, checks that no
patch changes the brace balance of the file it edits, and finally greps the fixed code
itself (one marker per patch) so a green run means every fix is really in the tree.
Exit status 0 = all patches apply and all markers are present. Last full run:
2026-12-19, 18 patches, 79 Debian patches at fuzz 0, 30 fixed-code checks.

## Building against the archived jessie sources

The image is based on the stock `debian:jessie` and installs its packages
from `archive.debian.org` (jessie is archived; the original `deb.debian.org`
suites no longer exist). The archive signing keys of the jessie and
stretch-era suites are expired, and the apt 1.8 / gnupg 1.4 in the jessie
image rejects any currently expired key regardless of the signature date
(KEYEXPIRED) - no keyring fixes this, the expiry is part of the keys. The
Dockerfile therefore installs the archive packages unauthenticated
(`--force-yes` + `Acquire::AllowInsecureRepositories=true`), the same
pattern this Dockerfile used against `deb.debian.org` before the archive.
Notes on the trust level:

- the packages are fetched over http from the canonical Debian archive;
- the rebuilt php5 source tarball is pinned by sha256 in the Dockerfile;
- the New Relic repository is still GPG-authenticated (live key from
  download.newrelic.com).

## Behavior changes (by design of the upstream minimal mitigation)

1. OOM and integer-overflow in memory allocation now terminate the worker process
   immediately (`_Exit(1)`) instead of `zend_bailout()` longjmp + 500.
   php-fpm replaces the child, Apache replaces the worker.
2. Session upload progress tracking is disabled (the `php_session_rfc1867_callback`
   tracking part is short-circuited) - same as the official 7.4 backport.
   Applications relying on `$_SESSION['_upload']` progress will stop updating it.
   The advisory itself recommends `session.upload_progress.enabled=0`.
3. `max_multipart_body_parts` (default -1 = `max_input_vars` + `max_file_uploads`)
   limits the number of parts in a multipart body; the INI is added by the patch.
4. Multipart part headers: only `Content-Disposition` / `Content-Type` are kept,
   duplicates are ignored (removes an OOM amplification vector).

# Security port: the 2026-11-19 php.net batch to php5.6

PHP 8.6.0 / 8.5.13 / 8.4.28 / 8.3.37 / 8.2.36 (2026-11-19) close a large batch of
CVEs. Unlike the 2026-10-21 batch, no backport branch was published for the
unsupported lines, so these are manual ports of the upstream security commits from
the PHP-8.3 line (released as 8.3.37); the 8.4.28 variant is referenced where the
5.6 port followed it. Each patch header names its upstream commit, GHSA id and the
deviations of that patch; this section is the summary.

## Ported (one CVE per patch, in `series` order)

- `CVE-2026-115560-session-upload-progress-php56.patch` - GHSA-658j-r8rw-q6mx /
  CVE-2026-115560: session.upload_progress lets the upload progress writer and the
  session reader disagree about the serialization format (the writer picks up a
  serializer / save path changed at runtime), which can end in an RCE. Ported as in
  upstream: the compiled default becomes `session.upload_progress.enabled = 0`,
  module globals get a safe value in GINIT, and a new
  `SESSION_CHECK_UPLOAD_PROGRESS_STATE` guard refuses runtime changes of
  `session.save_handler`, `session.serialize_handler`, `session.save_path` and
  `session.name` while upload progress is on.
- `CVE-2026-126714-session-file-truncate-php56.patch` - GHSA-fm2m-fjf5-v3cp /
  CVE-2026-126714: `ps_write_files()` truncated the session file only when the new
  data was shorter than the old data, so an interrupted write leaves the tail of the
  previous session behind the new one - and that tail is unserialized by the next
  request. Now always truncated first, with the error checked. This is the one that
  matters most for this image: file sessions plus the `php` serializer is the default.
- `CVE-2026-128064-mixed-case-tls-php56.patch` - GHSA-f6gg-rchx-xw8j /
  CVE-2026-128064: the stream wrapper lookup is case-insensitive while
  `php_url_parse()` keeps the case of the scheme, so `HTTPS://` (and `FTPS://`)
  reached the plain wrapper with `use_ssl` computed from a byte compare of
  `scheme[4]` - plaintext, with the Authorization header and the body in the clear.
  Now compared with `strcasecmp()`.
- `CVE-2026-128090-phar-pubkey-php56.patch` - GHSA-68fq-fh7h-f8gr /
  CVE-2026-128090: the signature type is not covered by the signature, so an OpenSSL
  signed phar can be downgraded to a keyless hash algorithm. `phar_verify_signature()`
  now refuses a non-openssl signature as soon as the archive's `.pubkey` file exists.
- `CVE-2026-129481-module-shutdown-bailout-php56.patch` - GHSA-g3vh-838c-65v7 /
  CVE-2026-129481: a bailout longjmp out of a module's request_shutdown_func used to
  skip the remaining modules (the whole loop sat in one `zend_try` without a
  `zend_catch`) and the worker kept serving. Each module shutdown is now wrapped and
  `_Exit(1)`s on bailout, as upstream does. The use-after-free itself (session
  `started_filename`) is an 8.x-only field and is not in 5.6 - this is the hardening
  half of the upstream commit.
- `CVE-2026-129496-log-err-timezone-php56.patch` - GHSA-gr4f-wgx5-jpfv /
  CVE-2026-129496: `php_log_err()` formatted its timestamp with a named timezone
  unconditionally in non-ZTS builds, i.e. it resolved a timezone through the date
  extension before that extension was usable. 5.6 is not actually vulnerable to the
  8.x use-after-free (no persistent timezone object holds a `timelib_tzinfo *` into
  the request scoped `DATEG(tzcache)`), so this is hardening only.
- `CVE-2026-129506-soap-dtd-php56.patch` - GHSA-4646-p932-gw34 /
  CVE-2026-129506: `cleanup_xml_node()` freed the DTD node while attribute-value
  entity references could still point into its content. SOAP is compiled in
  (`--enable-soap`); as in 8.x, this path runs on WSDL/schema documents, not on the
  request packet.
- `CVE-2026-15353-soap-array-size-php56.patch` - GHSA-q23r-hr55-xmpg /
  CVE-2026-15353: an empty `SOAP-ENC:arraySize` made `calc_dimension_12()` return 0,
  `get_position_12()` allocated no room for `dims` and the caller wrote `dims[0]`.
  One line, same as upstream.

## Deviations from upstream, in short

The patch headers repeat these per patch; they are collected here because they are
the reason the hunks do not look like upstream's:

- 5.6 API substitutions: `php_error_docref(..., E_WARNING, ...) + return FAILURE`
  instead of `zend_throw_error()`; `strcasecmp()` instead of
  `zend_string_equals_literal_ci()`; `zend_bool` instead of `bool`; `TSRMLS_CC` on
  the calls that do not take it in 8.x.
- CVE-2026-115560 guards the four session INI entries that can actually cause a
  serializer/save-path mismatch. Upstream also guards its
  `OnUpdateSessionLong/String/Bool` handlers; 5.6 registers the shared Zend
  `OnUpdateLong/String/Bool` for the remaining session entries, so covering them
  would mean adding three session-specific handlers and rewiring ~20 INI entries.
- CVE-2026-129496 uses `PG(modules_activated)` only. Upstream also requires
  `EG(active)`, which is already cleared before `zend_deactivate_modules()`: ported
  verbatim it would render every request-shutdown log line in GMT.
- CVE-2026-129481 uses `_Exit(1)` (see the C89 note in the 2026-10-21 section).

## Behaviour changes (by design)

1. `session.upload_progress.enabled` now defaults to 0 (the compiled default; the
   image's php.ini leaves the setting commented out, so it takes effect). Upload
   progress bars stop working unless an application enables the setting explicitly.
   The 2026-10-21 patch already short-circuited the tracking callback, so compared to
   the current image nothing functional changes.
2. `ini_set('session.save_handler'|'session.serialize_handler'|'session.save_path'|'session.name')`
   at runtime is refused with an E_WARNING while `session.upload_progress.enabled`
   is On. Before, it was allowed and is exactly the mismatch the CVE exploits.
3. Session files are truncated before every write; a failing `ftruncate()` is now a
   warning and the session is not saved, instead of a silent partial overwrite.
4. `HTTPS://` / `FTPS://` (mixed case) now really use TLS. Anything that depended on
   those URLs going to port 21/80 in plaintext breaks - that was the vulnerability.
5. A phar whose `.pubkey` exists but whose signature is not openssl is rejected.
6. A bailout during module request shutdown ends the worker (`_Exit(1)`); Apache
   respawns it. Same trade-off as the OOM change of 2026-10-21.
7. Error-log lines emitted before the modules are activated are stamped in UTC
   instead of the configured timezone (they used to resolve a timezone through a
   not-yet-usable date extension).

## Not applicable to this image

| CVE | area | why |
|---|---|---|
| CVE-2026-129289, -129291, -129292 | php-fpm | the image is Apache 2.4 prefork + mod_php, there is no php5-fpm |
| CVE-2026-129538 | `sapi/cgi` path info | no php5-cgi in the image. Note: 5.6 `sapi/cgi/cgi_main.c` has the same unguarded `env_path_info + pilen - slen`, so this fix is needed the day anybody installs php5-cgi |
| CVE-2026-127960 | folded request header DoS | 5.6 reads headers line by line into a fixed `HTTP_HEADER_BLOCK_SIZE` buffer and never concatenates folded values |
| CVE-2026-129474 | Zend trampolines | 5.6 has no trampolines in `Zend/` |
| CVE-2026-129182 | last fatal error backtrace | `EG(last_fatal_error_backtrace)` does not exist in 5.6 |
| CVE-2026-129501 | `Dom\XMLDocument` | 8.4+ API, not in 5.6 |
| CVE-2026-129438 | `Uri\Rfc3986` | 8.4+ API, not in 5.6 |
| CVE-2026-48841 | bundled uriparser | 5.6 does not bundle uriparser |

## Verified (2026-11-20)

- `verify-patches.sh` run against the pinned jessie php5 source: all 9 patches of
  `series` (1 from 2026-10-21 + 8 new) apply with `--fuzz=0` on top of the official
  79-patch debian series, brace balance unchanged, all 14 fixed-code markers present.
  Negative check: dropping a patch from `series` fails the run.
- The C shape of the new constructs (nested `zend_try`/`zend_catch` around the module
  shutdown loop, the `SESSION_CHECK_UPLOAD_PROGRESS_STATE` expansion in both TSRM
  forms, the one-liners) compiles clean in isolation with
  `gcc -std=gnu89 -pedantic-errors -Wall -Wextra`.
- NOT verified: the actual compile and `dpkg-buildpackage` (no docker in the
  environment where the patches were written) and runtime behaviour. The compile is
  the step that can still bite: `docker build --target build-php56 .` is the check.

# Security port: the 2026-12-17 php.net batch to php5.6

PHP 8.5.14 / 8.4.29 / 8.3.38 / 8.2.37 / 8.6.1 (2026-12-17) close 15 CVEs. As in
the 2026-11-19 batch, there is no backport for the unsupported lines, so these are
manual ports of the PHP-8.3 commits. 10 CVEs apply to this image and are shipped as
9 patches (one patch closes both shell-escaping CVEs); each patch header names its
upstream commit, GHSA id and the deviations of that port.

## Ported (in `series` order)

- `CVE-2026-128988-150185-shell-escaping-php56.patch` - GHSA-8w5p-3fr7-83xp /
  CVE-2026-128988 plus GHSA-m3cg-vcm6-v2vc / CVE-2026-150185: a byte that a
  byte-oriented shell reads as syntax was copied unchanged when the C library
  reported it as part of a multibyte character. `escapeshellcmd()` and
  `escapeshellarg()` now escape each byte of a character containing ASCII syntax,
  insert `''` before a backslash that could be taken as a trail byte, split a digit
  that can start a GB18030 character, and reset `php_mblen(NULL, 0)` between calls
  (the ZTS state fix).
- `CVE-2026-150690-opcache-shared-cache-php56.patch` - GHSA-846w-7xwm-8x7c /
  CVE-2026-150690: OPcache shared hash entries were linked into the bucket chain
  before all fields were ready, and an alias stored its pointer and indirect flag
  separately, so an unlocked reader could see a half-updated entry. `data` is now a
  tagged `zend_uintptr_t` published atomically with the hash slot; aliases resolve
  through the whole chain. The image has OPcache enabled with the shared cache.
- `CVE-2026-150728-session-id-validation-php56.patch` - GHSA-8mvj-9vcm-2r68 /
  CVE-2026-150728: the files session handler built its path from an unvalidated ID
  before strict-mode validation, leaking path existence. Validation now runs first.
- `CVE-2026-151055-soap-selfref-attribute-php56.patch` - GHSA-m3cq-rxj5-32q9 /
  CVE-2026-151055: a schema attribute whose `ref` points at itself recursed without
  a guard. A pointer-keyed in-progress set now raises an E_ERROR on cycles.
- `CVE-2026-151056-soap-schema-group-depth-php56.patch` - GHSA-2j6r-mvv5-p6pf /
  CVE-2026-151056: schema `group` / `attributeGroup` fixups recursed without a
  limit. The same in-progress set plus a 2048-deep `fixupDepth` guard stops both
  cycles and long chains. SOAP is compiled in (`--enable-soap`).
- `CVE-2026-151070-mysqlnd-gb18030-php56.patch` - GHSA-2pc2-jj6q-5rph /
  CVE-2026-151070: `mysqlnd` escaping returned a wrong length for a lone GB18030
  lead byte, so the backslash added before a following quote became part of a
  multibyte character and the quote reached the server unescaped (SQL injection).
- `CVE-2026-151083-mysqlnd-packet-overread-php56.patch` - GHSA-588p-2r25-9crr /
  CVE-2026-151083: truncated greeting and column-definition packets were parsed
  past their end. Length checks and `premature_end` handling are now in place.
- `CVE-2026-151113-apache-errordocument-reentry-php56.patch` -
  GHSA-6mvj-rw88-vq2q / CVE-2026-151113: an Apache ErrorDocument or body error
  could re-enter mod_php while a request was still active. The active request is
  tracked separately from `SG(server_context)`; nested requests run as includes
  only when they really descend from it, otherwise they are deferred until after
  PHP shutdown via three output filters. Output, headers and flush calls from an
  interrupted request are discarded.
- `CVE-2026-150630-apache-include-bailout-php56.patch` -
  GHSA-q3c8-9r63-7m6r / CVE-2026-150630: a fatal error raised inside a nested
  Apache request callback could be swallowed and leave the including script with
  an inconsistent VM stack. The bailout is stored and resumed at the next SAPI
  callback; `EG(argument_stack)->top` and `EG(current_execute_data)` are saved around the
  include. This patch must stay after the previous Apache patch, as upstream.

## Deviations from upstream, in short

- PHP 8.3 uses `zend_string`, `zend_bool`/`bool`, `zend_atomic.h`, `php_mb_reset()`
  and `zend_hash_index_add_ptr()`; 5.6 uses `char*`/`uint`, `int`, GCC `__atomic`
  builtins (gcc 4.9 in jessie), `php_mblen(NULL, 0)` and a `zend_uintptr_t` stored
  as a hash value. `TSRMLS_CC` is kept where 5.6 needs it.
- Shell escaping: only the POSIX half of the upstream commit is ported. The Windows
  code-page decoder has no counterpart in this Linux image.
- OPcache: the JIT and file-cache callers added by the 8.x commit do not exist in
  5.6. `zend_accel_hash_unlink()` has no callers and is removed, like upstream.
  Unlike the first port, the bucket heads are stored in a `zend_uintptr_t` array
  so the atomic helpers do not alias a pointer-to-pointer object.
- SOAP: upstream's `typeDepths` optimisation is not ported. Resolved groups may be
  walked again, but the depth limit and cycle set still stop the crash.
- Apache: `PHP_SCRIPT` is `"php5-script"`, the request struct has no
  `ZEND_TLS`/C99 `bool`, and 5.6 has no `EG(vm_stack_top)` (its equivalent is `EG(argument_stack)->top`);
  the `zend_try` macros need an explicit
  `zend_catch`. The upstream `.phpt` Apache tests are not ported (the image does
  not ship the upstream Apache test runner).

## Not applicable to this image

| CVE | area | why |
|---|---|---|
| CVE-2026-150387 | php-fpm | no php5-fpm in this image |
| CVE-2026-151112 | PDO_Firebird | no Firebird extension |
| CVE-2026-150691 | JIT | 5.6 has no JIT |
| CVE-2026-150739 | date DST rules | 5.6 has no cycle over timezone rules in the affected code |
| CVE-2024-8928 | temporary files in CGI/FPM paths | no php5-cgi/php5-fpm; 5.6 has no hard timeout/OOM exits in those paths |

## Verified (2026-12-18)

- `verify-patches.sh` run against the pinned jessie php5 source: all 18 patches of
  `series` apply with `--fuzz=0` on top of the official 79-patch debian series,
  brace balance unchanged, all fixed-code markers present.
- The C shape of the new constructs (atomic helpers, multibyte shell helpers,
  schema fixup guards, Apache filters/bailout) compiles clean in isolation with
  `gcc -std=gnu89 -pedantic-errors -Wall -Wextra`.
- NOT verified: the actual compile and `dpkg-buildpackage` (no docker in the
  environment where the patches were written). Run
  `docker build --target build-php56 .` on the host before shipping.

# ImageMagick policy: CERT bulletin 2026-11-13 (kb.cert.org/vuls/id/580079)

CERT advisory (opennet.ru/66679): two old vulnerabilities in the default
configuration of ImageMagick, exploitable by a file that is processed through
ImageMagick - an SVG referencing a resource with the `MSL:` protocol (MSL
scripts can write files), or PostScript content disguised as JPEG/PNG that is
rendered by the external Ghostscript interpreter (whose `-dSAFER` does not
protect `/tmp`, and which additionally had a `-dSAFER` bypass published in
October 2026). Confirmed in Ruby on Rails, WordPress, MediaWiki, ownCloud
Classic, Redmine and AI image tools.

The image ships ImageMagick 6.8.9.9-5+deb8u12 (the last jessie-security
update); its configuration directory is versioned: `/etc/ImageMagick-6/`
(not `/etc/ImageMagick` as in the advisory).

`security/policy.xml` (installed by the Dockerfile on top of the stock
conffile) is the stock file plus a CERT block:

- the stock part (unchanged) already disables the ImageTragick (2016) coders
  `EPHEMERAL, URL, HTTPS, MVG, MSL, TEXT, SHOW, WIN, PLT` (Debian patch 0076)
  and indirect `@*` filenames, and sets the cache shared-secret. The MSL line
  of the CERT block is therefore already covered and not duplicated;
- the CERT part adds:
  - the delegate block - no Ghostscript (or similar) external rendering:
    `delegate rights="none" pattern="gs"` plus the format tokens
    `ps*`, `eps*`, `pdf*`, `xps*`, `pcl*`, `svg*`. In 6.8.9 the delegate
    policy is checked in two places: `ExternalDelegateCommand()` matches
    the program name right before exec, and `InvokeDelegate()` matches the
    decode/encode format names. The Debian build
    calls `gs` as an external command (no libgs linked into libMagickCore),
    so the `gs` line gates every PS/EPS/PDF rendering path; which of the two
    checks is actually on the code path of the dangerous formats is explained
    in the site-policy note below;
  - `coder rights="none" pattern="{PS,PS2,PS3,EPS,EPS2,EPS3,EPI,EPSF,EPSI,EPT,
    EPT2,EPT3,PDF,AI,EPDF,PDFA,POCKETMOD,XPS,PCL}"` - `ReadImage()`/
    `WriteImage()` (in 6.8.x these live in `constitute.c`) check the coder
    policy against the content-detected format before any coder runs, so the
    PS/PDF/AI/XPS/PCL family cannot be opened or written, disguised or not.
    The brace list is supported by the 6.8.x glob matcher (`GlobExpression()`
    handles `{a,b,c}`);
- and, beyond the CERT recommendation, per site policy (the "Site policy"
  comment in the file):
  - delegate binaries `gxps`, `pcl6`, `rsvg-convert`, `inkscape` - the
    program names /etc/ImageMagick-6/delegates.xml (jessie) actually uses
    for the xps:*, pcl:*, svg and svg:decode entries. This is the operative
    delegate check in 6.8.9: the ps/pdf/svg/xps/pcl coders look up their
    delegate with `GetDelegateInfo()` (a plain lookup, no policy check) and
    call `ExternalDelegateCommand()` directly, so of the two delegate checks
    only the program-name one is on their code path;
  - uppercase format names as delegate patterns (`{PS,PS2,PS3,EPS,EPS2,EPS3,
    EPI,EPSF,EPSI,EPT,EPT2,EPT3,PDF,AI,XPS,PCL}` and `{SVG,SVGZ,MSVG}`) -
    insurance: in 6.8.9 the format-name delegate check (`InvokeDelegate()`)
    is not on the code path of these formats (they have built-in coders;
    `InvokeDelegate()` with the format name only runs for delegate-only
    formats, mpeg/dng and the display tools). The policy matcher is
    case-sensitive (policy.c passes case_insensitive=MagickFalse to
    GlobExpression), so the uppercase patterns are distinct from the
    lowercase ones above, and this layout changes in ImageMagick 7;
  - `coder rights="none" pattern="{SVG,SVGZ,MSVG}"` - no SVG processing at
    all. SVG, SVGZ (zip-compressed SVG) and MSVG (the built-in mini-SVG
    parser, "ImageMagick's own SVG internal renderer") are three separate
    format names registered in coders/svg.c; a bare `SVG` pattern matches
    neither `SVGZ` nor `MSVG` (case-sensitive glob, no wildcards), so each
    name must be listed. The advisory does not ask to block SVG itself;
    it is blocked as an extra precaution for image-upload handling.

Effect by design: applications in the container can no longer convert
PostScript/PDF family images through imagick (neither read nor write), and
SVG is no longer processable under any of its format names (SVG, SVGZ,
MSVG; site policy, see above). Web formats (jpeg/png/webp/gif) are
unaffected; pngquant/jpegoptim/optipng are invoked directly by the
applications and do not go through the ImageMagick
policy.

Verified 2026-11-13: the final file was exercised live against ImageMagick
7.1.2 - with it, `identify` of a PDF, a PS file and an SVG fails with "not
authorized by the security policy" while PNG handling and the png->webp
delegate work. The 6.8.9 enforcement points were verified in the 6.8.9.9
source: the ReadImage/WriteImage coder gate (constitute.c, case-sensitive
match against the detected format name), the ExternalDelegateCommand
program-name gate (delegate.c), the InvokeDelegate format-name gate and its
callers (only delegate-only formats, mpeg/dng, display), the case-sensitive
policy matcher (policy.c passes case_insensitive=MagickFalse to
GlobExpression), and the separate SVG/SVGZ/MSVG format registrations
(coders/svg.c). Note: `xmllint
--valid` flags a pre-existing glitch in the stock file itself - the internal
DTD does not enumerate the `cache` domain of the stock shared-secret line;
ImageMagick does not validate against that DTD, and the line is stock.

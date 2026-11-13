# Security port: CVE-2026-109618 / CVE-2026-109619 (RCE) to php5.6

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

- `CVE-2026-109618-109619-php56.patch` - manual port to php5 5.6.40+dfsg-0+deb8u12
  (Debian jessie), generated against the tree with the full 86-patch debian series applied.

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
(applying the official debian series), appends the patches to `debian/patches/series`,
applies them with `patch -p1 --forward`, and runs `dpkg-buildpackage -b`
(nocheck, build-deps unchecked). If you build the debs out-of-tree instead:

php5 (jessie, format 3.0 quilt):

    cp CVE-2026-109618-109619-php56.patch debian/patches/
    echo CVE-2026-109618-109619-php56.patch >> debian/patches/series # last series entry
    patch -p1 --forward < debian/patches/CVE-2026-109618-109619-php56.patch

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

## ImageMagick policy: CERT bulletin 2026-11-13 (kb.cert.org/vuls/id/580079)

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

# Review of issue #89 / PR #90: modernize the nginx TLS configuration

- Issue: https://github.com/GeoNode/geonode-docker/issues/89
- PR: https://github.com/GeoNode/geonode-docker/pull/90 (one file: `docker/nginx/nginx.https.available.conf.envsubst`)
- Reviewed on 2026-11-19 against master `9530d40` (nginx 1.31.8)

## Summary

The concern is partly valid, and the PR fixes the TLS part correctly. It should not be merged as-is:

- The HSTS header it adds does not reach most responses, including `/`.
- `http2 on;` overrides the `HTTP_VERSION` toggle introduced in #82.
- `listen [::]:443 ssl;` can stop nginx from starting on hosts without IPv6, and it is incomplete.
- HSTS with a 2-year `max-age` and `includeSubDomains` is too aggressive as an unconditional default.

Requested changes and a proposed implementation are listed at the end.

## How it was tested

The image was built twice from `docker/nginx`, once from master and once with the PR diff applied. Both are nginx 1.31.8 on Alpine with OpenSSL 3.5.9.

Each was run with `HTTPS_HOST=localhost`, `LETSENCRYPT_MODE=disabled` (self-signed certificate) and a stub upstream standing in for `django` and `geoserver`. They were probed from the host with `openssl s_client` (OpenSSL 3.5.5) and `curl`.

Not tested: a real SSL Labs scan, real legacy clients, a host with IPv6 disabled at kernel level.

## Is the concern real?

"Unsafe" is overstated, but the current configuration is outdated.

| Check on master | Result |
|---|---|
| TLS 1.0 / 1.1 | Listed in `ssl_protocols` but rejected at handshake. Not actually offered. |
| TLS 1.2 | Works, negotiates `ECDHE-RSA-AES256-GCM-SHA384` with X25519. |
| TLS 1.3 | Disabled, because the explicit `ssl_protocols` list omits it. |
| Static-RSA key exchange (no forward secrecy) | Accepted (`AES128-SHA`). |
| CBC/SHA1 suites | Accepted (`ECDHE-RSA-AES128-SHA`). |
| Camellia suites | Accepted (`ECDHE-RSA-CAMELLIA256-SHA384`). |
| DHE suites | Rejected (no DH parameters configured). |
| 3DES / RC4 | Not available in this OpenSSL build. |
| HSTS | Not sent by nginx. Django sends it on the responses it generates: the demo sites return `Strict-Transport-Security: max-age=3600; includeSubDomains` on pages and API calls (GeoNode defaults). Static files, uploaded files and GeoServer responses carry no HSTS header. |

A scanner will therefore flag the weak suites, the missing TLS 1.3 and the missing HSTS.

## What the PR changes, and what was measured

The TLS values match the TLSRef 6.0 "intermediate" profile exactly (protocols, cipher list, curve list, HSTS max-age). TLSRef is the community successor of Mozilla's SSL Configuration Generator.

| Check on the PR image | Result |
|---|---|
| TLS 1.0 / 1.1 | Rejected. |
| TLS 1.2 | Works, same suite as master. |
| TLS 1.3 | Works, `TLS_AES_256_GCM_SHA384` with the `X25519MLKEM768` post-quantum hybrid group. |
| Static-RSA, CBC/SHA1, Camellia | Rejected. |
| `nginx -t` | Passes. |

## 1) Can it break existing deployments?

**HTTP-only deployments (`HTTPS_HOST` empty):** not affected, the file is not included.

**TLS protocols and ciphers: low risk.** Clients that can only do static-RSA or CBC lose access. The guideline lists the oldest supported clients as Firefox 31.3, Chrome 49, Safari 9, Android 4.4.2, Java 8u161, OpenSSL 1.0.1l, and Edge 15 / IE 11 on Windows 10. Windows 7 / 8.1 / Server 2012 R2 clients are probably cut off when the certificate is RSA; this is from memory and was not tested.

**`ssl_ecdh_curve` with `X25519MLKEM768`: fine on this image.** It needs OpenSSL 3.5 or later. nginx would refuse to start if the image were built with an older base through the `NGINX_VERSION` build argument.

**`http2 on;` in the server block: regression.** It overrides `http2 $HTTP2_TOGGLE;` from `nginx.conf.envsubst`.

| `HTTP_VERSION` | master | PR |
|---|---|---|
| default (2) | `h2` | `h2` |
| `1.1` | `http/1.1` | `h2` |

**`listen [::]:443 ssl;`: possible startup failure.** nginx aborts on an IPv6 `listen` when the host kernel has IPv6 fully disabled (`ipv6.disable=1`). This could not be tested here. With IPv6 disabled only through the `net.ipv6.conf.all.disable_ipv6=1` sysctl the container starts normally. The change is also incomplete: port 80, which serves the redirect and the ACME challenge, stays IPv4-only.

**HSTS with `max-age=63072000; includeSubDomains`: the riskiest change.**

- Browsers cache it for 2 years. Reverting the image does not undo it.
- `includeSubDomains` forces HTTPS on every subdomain of the GeoNode host. This matters when GeoNode is served from an organisation's apex domain.
- It also applies to other ports on the same hostname, so plain-HTTP services next to GeoNode stop being reachable from browsers that visited it.
- Browsers ignore HSTS on untrusted certificates, so the default self-signed setup is not affected.

## 2) Are the changes OK, and do they cover the security problems?

The TLS part is good and covers the real gaps.

The HSTS part does not work as written. nginx drops a server-level `add_header` in any location that defines its own, and `geonode.conf.envsubst` has `add_header` lines in `location /` and in the static file blocks.

| Path on the PR image | HSTS header |
|---|---|
| `/` | missing |
| `/api/v2/resources.json` | missing |
| `/static/foo.js` | missing |
| `/uploaded/x.png` | missing |
| `OPTIONS /` | missing |
| `/geoserver/web/` | present |
| `/static/nofile` (no extension match) | present |

A scanner that checks `/` would still report HSTS as missing.

## Requested changes

1. Remove `http2 on;` so the `HTTP_VERSION` toggle keeps working.
2. Drop `listen [::]:443 ssl;` from this PR. IPv6 can be handled separately, for both 80 and 443, with a guard for hosts without IPv6.
3. Make HSTS opt-in through an environment variable, off by default or with a short `max-age` and no `includeSubDomains`.
4. Repeat the HSTS `add_header` in every block of `geonode.conf.envsubst` that sets its own headers, so it reaches every location.

`add_header_inherit merge;` looks like a one-line alternative for item 4, but it should not be used here. It applies recursively, so the `OPTIONS /` preflight block also inherits the headers of `location /` and returns both `Access-Control-Allow-Credentials: true` and `false`.

## Proposed implementation

The local branch `nginx-tls-hardening` (four commits on top of master) implements these changes and upgrades nginx to 1.31.9:

- TLS 1.2 and 1.3 only, with the TLSRef "intermediate" ciphers and curves. `ssl_session_timeout` stays at `10m`: the `1d` in PR #90 is a default of the configurator tool, not part of the guideline.
- No `http2 on;` and no IPv6 listener.
- HSTS is off by default. Setting `HSTS_HEADER` to the header value enables it, for example `HSTS_HEADER=max-age=31536000; includeSubDomains`. The header is sent only over https. The value is not validated.
- `server_tokens off;`, so the nginx version no longer appears in the `Server` header and in the built-in error pages.

Tested on the built image (nginx 1.31.9, OpenSSL 3.5.9):

| Check | Result |
|---|---|
| `HSTS_HEADER` unset | No HSTS header on any tested path, including `OPTIONS /`. |
| `HSTS_HEADER=max-age=31536000; includeSubDomains` | Exactly one HSTS header with that value on `/`, `/api/v2/...`, `/geoserver/web/`, `/static/*`, `/uploaded/*` and `OPTIONS /`. `OPTIONS /` still returns a single `Access-Control-Allow-Credentials: true`. |
| Plain http (redirect vhost, `127.0.0.1` vhost, http-only deployment) | No HSTS header. |
| `HTTP_VERSION=1.1` | Negotiates `http/1.1`; default negotiates `h2`. |
| TLS | 1.0 / 1.1, static-RSA, CBC and Camellia rejected. TLS 1.2 and 1.3 work, 1.3 with `X25519MLKEM768`. |

| `Server` header and error pages | `nginx`, no version. |

`HSTS_HEADER` is not documented anywhere yet. It would also need to be added to the `.env` samples in GeoNode and geonode-project. Docker Compose reads the unquoted example line above correctly from an `.env` file.

## Pre-existing issues, not caused by the PR

- The port 80 redirect to HTTPS is a 302, not a 301.
- A request to port 443 with an unknown hostname is served by the GeoNode server block (HTTP 200) instead of being dropped. The catch-all server with `return 444` is the default only for port 80. Same behaviour on master and on the PR.

# Single sign-on with RAKUB's Windows domain

Single sign-on is **off** by default (`RAKUB_SSO_MODE=off`): everyone signs in with an
HRMS username and password. Two modes can be switched on. In every mode the `superadmin`
account keeps its local password, so an administrator can always get in.

## What RAKUB IT provides

- The NetBIOS domain name (e.g. `RAKUB`) and the domain controllers' host names.
- For `ldap`: LDAPS (port 636) enabled on the domain controllers, with a certificate the
  HRMS server trusts (imported into *Local Computer > Trusted Root Certification
  Authorities* if it is RAKUB's own CA). Firewall 636 open from the HRMS server.
- For `iis_windows`: the HRMS server joined to the domain, and the HRMS site in the
  browsers' *Local intranet* zone (Group Policy) so they sign in silently.
- The list of users to link: HRMS username -> Windows account (`DOMAIN\user`).

## Linking users

An administrator with users_roles edit sets, on the user (`PATCH /api/v1/admin/users/{id}`
or the Users screen):

| auth_source | Meaning |
|---|---|
| `local` | HRMS password only (default) |
| `sso` | Windows sign-in only; no HRMS password rules apply to this user |
| `both` | either (in `ldap` mode the password is checked against the domain) |

and `sso_subject` = `domain\user` (stored in lower case, unique). `sso` and `both` need a
subject. The change follows the approval rule for users_roles when one is configured.

## Mode `iis_windows` (silent Windows sign-in)

IIS authenticates the browser with Kerberos/NTLM and forwards the user to the API.

1. In IIS, on the HRMS site add an application (or virtual path) for `/api/v1/auth/sso`
   with **Windows Authentication on and Anonymous off**; the rest of the site stays
   anonymous.
2. Add a URL Rewrite rule **before** the general API rule:

```xml
<rule name="SSO" stopProcessing="true">
  <match url="^api/v1/auth/sso$" />
  <serverVariables>
    <set name="HTTP_X_FORWARDED_PROTO" value="https" />
    <set name="HTTP_X_REMOTE_USER" value="{LOGON_USER}" />
    <set name="HTTP_X_SSO_PROXY_SECRET" value="<the secret>" />
  </serverVariables>
  <action type="Rewrite" url="http://127.0.0.1:8000/api/v1/auth/sso" />
</rule>
```

   Also make sure every other rule **clears** `HTTP_X_REMOTE_USER` and
   `HTTP_X_SSO_PROXY_SECRET` (set them to an empty value), so a browser cannot send them.
3. Settings:
   ```
   RAKUB_SSO_MODE=iis_windows
   RAKUB_SSO_PROXY_SECRET=<48 random characters, the same value as in web.config>
   ```
4. Restart the API service.

The API trusts `X-Remote-User` only when `X-SSO-Proxy-Secret` matches (constant-time
compare); otherwise the header is ignored. A linked, active user gets a normal session
(same cookie, CSRF and timeouts). Unlinked or inactive: 401 `sso_not_linked` - the user
can still use the normal sign-in page. Each SSO sign-in is recorded in
`hr.login_attempts` with reason `sso`.

## Mode `ldap` (domain password on the HRMS sign-in page)

The user types the Windows password on the normal sign-in page; the API checks it with an
LDAPS bind as `DOMAIN\user`.

```
RAKUB_SSO_MODE=ldap
RAKUB_LDAP_URL=ldaps://dc1.rakub.local:636
RAKUB_LDAP_DOMAIN=RAKUB
```

Users with `auth_source` `sso` or `both` are checked against the domain; `local` users and
`superadmin` keep using their HRMS password. Lockout after failed attempts works as for
local users. Empty passwords are always refused.

## Turning it off

Set `RAKUB_SSO_MODE=off` and restart the API. Users linked as `sso` then cannot sign in
until an administrator sets `auth_source` back to `local` and resets their password.

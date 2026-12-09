# Using Keycloak to login (nextcloud-oidc-login app)

This is a part of the documents of [Nextcloud-Gfarm](../README.md).

## Keycloak configurations

(SEE ALSO: <https://github.com/pulsejet/nextcloud-oidc-login>)

- Summary
  - Create new realm
  - Create new client
    - `Access Type`:`confidential`
    - `Valid Redirect URI`: `https://<Nextcloud name>/*`
    - `ID Token Signature Algorithm`: `RS256`
    - Please check and copy (and paste): `Credentials` -> 'Secret'
  - Set quota attributes (`Mapper Type`) (optional)
    - Add `User Attribute`
      - `Name`,`User Attribute`, and `Token Claim Name` : `ownCloudQuota`
      - `Claim JSON Type` : `String`
    - Add `User Client Role`
      - `Name` and `Token Claim Name` : `ownCloudGroups`
      - select your Client ID
      - `Claim JSON Type` : `String`
    - Edit `Attributes` for each user
      - `Key` : `ownCloudQuota`
      - `Value` : your preferred limit (in bytes)
  - Add users

## Nextcloud-Gfarm configurations

- config.env (additional parameters)

```text
KEYCLOAK_PROTOCOL=<http or https>
KEYCLOAK_PORT=...
KEYCLOAK_REALM=...
# or OIDC_LOGIN_URL=...  (when not using Keycloak)
OIDC_LOGIN_ENABLE=1
OIDC_LOGIN_CLIENT_ID=...
OIDC_LOGIN_CLIENT_SECRET=...
OIDC_LOGIN_DEFAULT_QUOTA=1000000000
```

- Details, and other parameters: `nextcloud/oidc.config.php.tmpl`
  - OIDC_LOGIN_DEFAULT_QUOTA: 0 or -1 means `Unlimited`
    - To let Nextcloud manage the quotas, comment out the line for it in
      `nextcloud/oidc.config.php.tmpl`.
- Run `make reborn` after that.

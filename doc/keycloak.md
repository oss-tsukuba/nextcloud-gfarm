# Using Keycloak to login (nextcloud-oidc-login app)

This is a part of the documents of [Nextcloud-Gfarm](../README.md).

Nextcloud users can log in with an OpenID Connect provider such as
Keycloak by the
[nextcloud-oidc-login](https://github.com/pulsejet/nextcloud-oidc-login)
app (oidc_login).  The app is downloaded from the Nextcloud app store
when the container starts with `OIDC_LOGIN_ENABLE=1`, so the container
needs access to the Internet.

This document was checked with Keycloak 26.4, Nextcloud 35 and
oidc_login 3.4.0.

## Keycloak configurations

The following names are those of the administration console of
Keycloak 26.4.

1. Create a realm (`Manage realms` -> `Create realm`).
2. Create a client (`Clients` -> `Create client`).
   - `General settings`: specify any name in `Client ID` (e.g.
     `nextcloud`), and press `Next`.
   - `Capability config`: turn on `Client authentication` (it was
     `Access Type`: `confidential` in old versions of Keycloak), and press
     `Next`.
   - `Login settings`: specify `https://<Nextcloud name>/*` in
     `Valid redirect URIs`, and press `Save`.
3. Configure the client.
   - `Advanced` tab -> `Fine grain OpenID Connect configuration` ->
     `ID token signature algorithm`: select `RS256`, and press `Save`.
   - `Credentials` tab: copy `Client Secret`.  It is specified in
     `OIDC_LOGIN_CLIENT_SECRET`.
4. Add users (`Users` -> `Create new user`), and set their passwords
   (`Credentials` tab of the user -> `Set password`).

The user name (`preferred_username`), the first name and the email
address in Keycloak are used as the user ID, the display name and the
email address in Nextcloud.

### Quota of each user (optional)

1. Define the user attribute: `Realm settings` -> `User profile` tab ->
   `Create attribute`, specify `ownCloudQuota` in `Attribute [Name]`, and
   press `Create`.
   - Without this, Keycloak does not save the attribute of users.
   - By default, only administrators can edit the attribute
     (`Who can edit?`).  Do not allow users to edit it.
2. Add a mapper to the client: `Clients` -> the client -> `Client scopes`
   tab -> `<Client ID>-dedicated` -> `Configure a new mapper` (or
   `Add mapper` -> `By configuration` when the client already has
   mappers) -> `User Attribute`.
   - `Name` and `Token Claim Name`: `ownCloudQuota`
   - `User Attribute`: select `ownCloudQuota`
   - `Claim JSON Type`: `String`
3. Specify the quota in bytes in `ownCloudQuota` of each user, which is
   displayed in the `Details` tab of the user.

The quota is applied when the user logs in.  See
`OIDC_LOGIN_DEFAULT_QUOTA` below for users without `ownCloudQuota`.

### Groups of each user (optional)

1. Add a mapper to the client in the same way as above, and select
   `User Client Role`.
   - `Client ID`: select the client
   - `Name` and `Token Claim Name`: `ownCloudGroups`
   - `Claim JSON Type`: `String`
   - `Multivalued`: `On` (default)
2. Create roles in the client (`Roles` tab of the client ->
   `Create role`), and assign them to users (`Role mapping` tab of the
   user -> `Assign role` -> `Client roles`).
3. Create the groups of the same names as the roles in Nextcloud.

A user is added to the Nextcloud groups of the same names as the roles
when the user logs in.  Groups that do not exist in Nextcloud are
ignored; they are not created automatically.  A user is also added to
the group `oidc` if it exists.

## Nextcloud-Gfarm configurations

Add the following parameters to `config.env`, and run `make reborn`.

```text
OIDC_LOGIN_ENABLE=1
OIDC_LOGIN_URL=https://<Keycloak name>/realms/<realm>
OIDC_LOGIN_CLIENT_ID=<Client ID>
OIDC_LOGIN_CLIENT_SECRET=<Client Secret>
OIDC_LOGIN_LOGOUT_URL=https://<Keycloak name>/realms/<realm>/protocol/openid-connect/logout?client_id=<Client ID>&post_logout_redirect_uri=https%3A%2F%2F<Nextcloud name>%2F
OIDC_LOGIN_DEFAULT_QUOTA=1000000000
```

- OIDC_LOGIN_ENABLE: enable the oidc_login app (1: enable, 0: disable
  (default))
- OIDC_LOGIN_URL: URL of the provider (the issuer)
  - Specify this for Keycloak 17 or later.  The default is
    `<KEYCLOAK_URL>/auth/realms/<KEYCLOAK_REALM>`, but the URL of Keycloak
    17 or later does not have `/auth` by default, and the default does
    not work.
  - KEYCLOAK_URL (default:
    `<KEYCLOAK_PROTOCOL>://<SERVER_NAME>:<KEYCLOAK_PORT>`),
    KEYCLOAK_PROTOCOL (default: http), KEYCLOAK_PORT (default: 51080)
    and KEYCLOAK_REALM (default: gfarm) are used only for the default
    values of OIDC_LOGIN_URL and OIDC_LOGIN_LOGOUT_URL.
- OIDC_LOGIN_CLIENT_ID: Client ID (default: SERVER_NAME)
- OIDC_LOGIN_CLIENT_SECRET: Client Secret
- OIDC_LOGIN_LOGOUT_URL: URL to which the user is redirected after
  logging out from Nextcloud
  - With the URL above, Keycloak asks whether to log out, and then
    redirects the user to Nextcloud.  `post_logout_redirect_uri` is the
    URL-encoded URL of Nextcloud, and should match `Valid redirect URIs`
    of the client.
  - The default is
    `<OIDC_LOGIN_URL>/protocol/openid-connect/logout?redirect_uri=...`.
    Keycloak 26.4 ignores `redirect_uri`, and the user stays on the page
    "You are logged out" of Keycloak.
- OIDC_LOGIN_DEFAULT_QUOTA: quota in bytes of the users who do not have
  `ownCloudQuota`
  - If it is empty (default) or 0, the quota is not set by oidc_login,
    and the default quota of Nextcloud is used (unlimited by default).
  - Do not specify -1.  An invalid quota is set.

For the other parameters of oidc_login, see and edit
`nextcloud/oidc.config.php.tmpl`, and run `make reborn`.

## Login and logout

- The login page of Nextcloud has the button `Log in with OpenID`,
  which redirects the user to the login page of Keycloak.  After the
  login, the user is redirected to Nextcloud.  The form of the account
  name and the password of Nextcloud is still displayed, and can be used
  by the local users such as `admin`.
- A Nextcloud user is created at the first login.  The display name
  cannot be changed in Nextcloud.
- `Log out` of Nextcloud redirects the user to Keycloak
  (OIDC_LOGIN_LOGOUT_URL).  Keycloak asks "Do you want to log out?",
  and redirects the user to the login page of Nextcloud.

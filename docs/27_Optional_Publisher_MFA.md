# Optional Publisher MFA

Effective policy: December 10, 2026. This supersedes mandatory Publisher AAL2
requirements in the earlier Phase A–F architecture and workflow documents.

Active Publishers can sign in with email/password and import, edit, publish,
unpublish, archive, delete and restore content with an AAL1 or AAL2 session.
Editors and Contributors retain their existing restricted roles; merely having
an authenticated account does not grant editorial or publication access.

TOTP enrollment and verification remain available under `/admin/mfa`. Password
sign-in returns to the validated local destination without forcing an MFA
challenge, including for accounts with an enrolled authenticator. No factors
are deleted and MFA factor ownership/verification protections remain unchanged.

The append-only migration `20261210090000_optional_publisher_mfa.sql` replaces
the mandatory assurance helper with `private.is_active_publisher()` and updates
the dependent mutation functions. It preserves fixed search paths, function
grants, active database membership checks, confirmation flags, optimistic locks,
audit records, lifecycle rules, and publication prerequisites. Anonymous/public
RLS, draft visibility, scheduled-publication visibility, and direct-write
revocations are unchanged. No service-role key is used by the application.

Application and database changes must both be deployed. Apply the reviewed
migration independently of Vercel after isolated database validation and a
remote dry run; then deploy the matching application. Never reset the linked
database. Run the application suite, lint, audit, production build, and pgTAP
matrix. The matrix covers password-only Publisher operations and denied
anonymous, non-member, inactive-member, lower-role, unconfirmed and stale writes.

Tradeoff: a Publisher password/session now suffices for publication; an enrolled
second factor is optional and is not an editorial authorization requirement.

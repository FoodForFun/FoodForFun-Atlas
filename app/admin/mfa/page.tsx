import Link from "next/link";

import { formatEditorialRole } from "@/app/_lib/auth/membership";
import { getAdminMfaState } from "@/app/_lib/auth/mfa-server";
import { requireEditorialAccess } from "@/app/_lib/auth/session";
import { SignOutForm } from "@/app/admin/_components/sign-out-form";
import { IncompleteSetupCleanupForm } from "@/app/admin/mfa/_components/incomplete-setup-cleanup-form";

type MfaStatusPageProps = {
  searchParams: Promise<{ status?: string | string[] }>;
};

export default async function MfaStatusPage({
  searchParams,
}: MfaStatusPageProps) {
  const access = await requireEditorialAccess("/admin/mfa");
  const mfa = await getAdminMfaState(access.identity.userId);
  const parameters = await searchParams;
  const status = Array.isArray(parameters.status)
    ? parameters.status[0]
    : parameters.status;

  return (
    <main className="admin-page">
      <header className="admin-header">
        <p className="eyebrow">Account security</p>
        <h1>Multi-factor authentication</h1>
        <p>
          Review enrolled authenticators and the assurance level of this signed-in
          session. MFA is optional; publishing still requires an active Publisher role.
        </p>
      </header>

      {status === "enrolled" && mfa.sessionState === "verified" ? (
        <p className="admin-status-banner" role="status">
          Authenticator enrollment is complete. This session is now AAL2.
        </p>
      ) : null}

      {status === "cleanup-complete" &&
      mfa.sessionState === "enrollment-required" &&
      !mfa.hasIncompleteTotpSetup ? (
        <p className="admin-status-banner" role="status">
          The incomplete authenticator setup was removed. Start a new setup only
          when you are ready.
        </p>
      ) : null}

      <section className="admin-session" aria-labelledby="mfa-session-heading">
        <div>
          <p className="eyebrow">Current session</p>
          <h2 id="mfa-session-heading">Assurance status</h2>
        </div>
        <dl>
          <div>
            <dt>Editorial role</dt>
            <dd>{formatEditorialRole(access.role)}</dd>
          </div>
          <div>
            <dt>Current assurance</dt>
            <dd>{mfa.currentLevel.toUpperCase()}</dd>
          </div>
          <div>
            <dt>Verified TOTP authenticators</dt>
            <dd>{mfa.verifiedTotpFactors.length}</dd>
          </div>
        </dl>
      </section>

      <section className="admin-mfa-actions" aria-labelledby="mfa-action-heading">
        <p className="eyebrow">Available action</p>
        <h2 id="mfa-action-heading">
          {mfa.sessionState === "verified"
            ? "This session has completed optional second-factor verification"
            : mfa.sessionState === "challenge-required"
              ? "Verify this session"
              : mfa.sessionState === "enrollment-required"
                ? "Enroll an authenticator"
                : "Refresh this session safely"}
        </h2>
        {mfa.sessionState === "verified" ? (
          <p>
            The session has completed a TOTP challenge. Database controls still
            evaluate role, membership, and AAL for each sensitive operation.
          </p>
        ) : null}
        {mfa.sessionState === "challenge-required" ? (
          <>
            <p>
              A verified authenticator is enrolled, but this password-only session
              is AAL1 until a current TOTP code is verified.
            </p>
            <Link className="admin-primary-link" href="/admin/mfa/challenge">
              Verify with authenticator
            </Link>
          </>
        ) : null}
        {mfa.sessionState === "enrollment-required" ? (
          <>
            <p>
              No verified TOTP authenticator is enrolled. Enrollment is required
              before a Publisher can complete publication-level operations.
            </p>
            <Link className="admin-primary-link" href="/admin/mfa/enroll">
              Enroll authenticator
            </Link>
          </>
        ) : null}
        {mfa.sessionState === "stale-session" ? (
          <p>
            The session or factor inventory is inconsistent. Sign out and sign
            in again before attempting an AAL2 operation. If this state
            persists, do not retry enrollment; ask the project owner to review
            the account&apos;s factors in the Supabase Dashboard.
          </p>
        ) : null}
      </section>

      {mfa.sessionState === "enrollment-required" &&
      mfa.hasIncompleteTotpSetup ? (
        <section
          className="admin-mfa-recovery"
          aria-labelledby="mfa-recovery-heading"
        >
          <div>
            <p className="eyebrow">Incomplete setup</p>
            <h2 id="mfa-recovery-heading">
              Remove incomplete authenticator setup
            </h2>
          </div>
          <div>
            <p>
              An unverified authenticator setup is present. Remove it without
              starting a replacement, then begin a new setup separately when
              you are ready.
            </p>
            <IncompleteSetupCleanupForm />
          </div>
        </section>
      ) : null}

      <footer className="admin-footer">
        <Link href="/admin">Return to the admin shell</Link>
        <SignOutForm />
      </footer>
    </main>
  );
}

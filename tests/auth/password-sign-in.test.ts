import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";
import ts from "typescript";
import { getSafeAdminRedirect } from "../../app/_lib/auth/redirects.ts";

function loadAction(signInWithPassword: (input: unknown) => Promise<unknown>) {
  const exports: Record<string, (state: unknown, form: FormData) => Promise<unknown>> = {};
  const source = ts.transpileModule(readFileSync("app/admin/actions.ts", "utf8"), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  vm.runInNewContext(source, {
    exports,
    require: (id: string) => {
      if (id === "next/navigation") return { redirect: (path: string) => { throw new Error(`redirect:${path}`); } };
      if (id.endsWith("/redirects")) return { getSafeAdminRedirect };
      if (id.endsWith("/site-url")) return {};
      if (id.endsWith("/auth-server")) return {
        createAuthenticatedServerSupabaseClient: async () => ({ auth: {
          signInWithPassword,
          mfa: { getAuthenticatorAssuranceLevel: () => { throw new Error("MFA must be optional at sign-in"); } },
        } }),
      };
      throw new Error(`Unexpected import ${id}`);
    },
  });
  return exports.signInAction;
}

function form(next = "/admin/stories/import") {
  const data = new FormData();
  data.set("email", "publisher@example.test");
  data.set("password", "test-password");
  data.set("next", next);
  return data;
}

test("password sign-in reaches the protected destination without MFA discovery", async () => {
  let calls = 0;
  const signIn = loadAction(async () => { calls++; return { error: null }; });
  await assert.rejects(signIn({}, form()), /redirect:\/admin\/stories\/import/);
  assert.equal(calls, 1);
});

test("password sign-in retains safe redirects and generic credential errors", async () => {
  const success = loadAction(async () => ({ error: null }));
  await assert.rejects(success({}, form("https://attacker.example")), /^Error: redirect:\/admin$/);
  const denied = loadAction(async () => ({ error: { message: "private provider detail" } }));
  const result = await denied({}, form()) as { status: string; message: string };
  assert.equal(result.status, "error");
  assert.doesNotMatch(result.message, /private provider detail/);
});

// Deletes the signed-in user's account. Profiles, computer links, queued text and AI usage are removed by
// `on delete cascade`. (Required by App Store Review Guideline 5.1.1(v).)
import { adminClient, error, json, preflight, requireUser } from "../_shared/http.ts";

Deno.serve(async (req) => {
  const early = preflight(req);
  if (early) return early;

  const user = await requireUser(req);
  if (!user) return error("Sign in again to delete your account.", 401);

  const { error: deleteError } = await adminClient().auth.admin.deleteUser(user.id);
  if (deleteError) {
    console.error("delete-account", deleteError.message);
    return error("Couldn't delete the account. Please try again or contact support.", 500);
  }
  return json({ deleted: true });
});

import { auth, defineMcp } from "@lovable.dev/mcp-js";
import getProfileTool from "./tools/get-profile";
import listTasksTool from "./tools/list-tasks";
import completeTaskTool from "./tools/complete-task";
import ensureDailyTasksTool from "./tools/ensure-daily-tasks";

// Direct supabase.co issuer — never the .lovable.cloud proxy. Built from the
// project ref that Vite inlines at build time so this stays import-safe.
const projectRef = import.meta.env.VITE_SUPABASE_PROJECT_ID ?? "project-ref-unset";

export default defineMcp({
  name: "focusai-mcp",
  title: "FocusAI",
  version: "0.1.0",
  instructions:
    "Tools for FocusAI, an AI-powered study companion. Use `get_profile` to see the signed-in student's credits and streak, `list_tasks` / `ensure_daily_tasks` to view their study tasks, and `complete_task` to mark a task done and award credits.",
  auth: auth.oauth.issuer({
    issuer: `https://${projectRef}.supabase.co/auth/v1`,
    acceptedAudiences: "authenticated",
  }),
  tools: [getProfileTool, listTasksTool, ensureDailyTasksTool, completeTaskTool],
});

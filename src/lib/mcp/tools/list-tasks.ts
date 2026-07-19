import { createClient } from "@supabase/supabase-js";
import { defineTool, type ToolContext } from "@lovable.dev/mcp-js";
import { z } from "zod";

function supabaseForUser(ctx: ToolContext) {
  return createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_PUBLISHABLE_KEY!, {
    global: { headers: { Authorization: `Bearer ${ctx.getToken()}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export default defineTool({
  name: "list_tasks",
  title: "List my tasks",
  description:
    "List the signed-in user's FocusAI study tasks. Optionally filter by completion state and limit the result count (default 20).",
  inputSchema: {
    only: z
      .enum(["all", "open", "completed"])
      .optional()
      .describe("Filter by completion state. Defaults to 'all'."),
    limit: z.number().int().min(1).max(100).optional().describe("Max tasks to return (1-100). Default 20."),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: async ({ only = "all", limit = 20 }, ctx) => {
    if (!ctx.isAuthenticated()) {
      return { content: [{ type: "text", text: "Not authenticated" }], isError: true };
    }
    let query = supabaseForUser(ctx)
      .from("tasks")
      .select("id, title, description, difficulty, credits_reward, is_completed, generated_date, created_at")
      .eq("user_id", ctx.getUserId())
      .order("created_at", { ascending: false })
      .limit(limit);
    if (only === "open") query = query.eq("is_completed", false);
    if (only === "completed") query = query.eq("is_completed", true);
    const { data, error } = await query;
    if (error) return { content: [{ type: "text", text: error.message }], isError: true };
    return {
      content: [{ type: "text", text: JSON.stringify(data ?? [], null, 2) }],
      structuredContent: { tasks: data ?? [] },
    };
  },
});

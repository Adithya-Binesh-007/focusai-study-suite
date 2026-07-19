import { createClient } from "@supabase/supabase-js";
import { defineTool, type ToolContext } from "@lovable.dev/mcp-js";

function supabaseForUser(ctx: ToolContext) {
  return createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_PUBLISHABLE_KEY!, {
    global: { headers: { Authorization: `Bearer ${ctx.getToken()}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export default defineTool({
  name: "ensure_daily_tasks",
  title: "Generate today's tasks",
  description:
    "Generate (or fetch) today's set of study tasks for the signed-in user. Safe to call repeatedly — returns the current day's tasks.",
  inputSchema: {},
  annotations: { readOnlyHint: false, idempotentHint: true, openWorldHint: false },
  handler: async (_input, ctx) => {
    if (!ctx.isAuthenticated()) {
      return { content: [{ type: "text", text: "Not authenticated" }], isError: true };
    }
    const client = supabaseForUser(ctx);
    const { error: rpcError } = await client.rpc("ensure_daily_tasks");
    if (rpcError) return { content: [{ type: "text", text: rpcError.message }], isError: true };
    const { data, error } = await client
      .from("tasks")
      .select("id, title, description, difficulty, credits_reward, is_completed, generated_date")
      .eq("user_id", ctx.getUserId())
      .eq("generated_date", new Date().toISOString().slice(0, 10))
      .order("created_at", { ascending: true });
    if (error) return { content: [{ type: "text", text: error.message }], isError: true };
    return {
      content: [{ type: "text", text: JSON.stringify(data ?? [], null, 2) }],
      structuredContent: { tasks: data ?? [] },
    };
  },
});

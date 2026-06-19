import { useCallback } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { useQueryClient } from "@tanstack/react-query";

// Maps task titles to their progress_type, target, and action route
export const TRACKABLE_TASKS: Record<string, { type: string; target: number; route?: string; actionLabel?: string }> = {
  "Ask AI 3 questions": { type: "ai_questions", target: 3, route: "/assistant", actionLabel: "Go to Assistant" },
  "Use Exam Mode": { type: "exam_mode_use", target: 1, route: "/assistant", actionLabel: "Go to Exam Mode" },
  "Download AI notes as PDF": { type: "pdf_download", target: 1, route: "/assistant", actionLabel: "Go to Assistant" },
  "Start a new AI conversation": { type: "new_conversation", target: 1, route: "/assistant", actionLabel: "Start Conversation" },
  "Upload a photo to AI": { type: "photo_upload", target: 1, route: "/assistant", actionLabel: "Upload Photo" },
  "Complete 5 other tasks": { type: "complete_tasks", target: 5 },
  "Visit the Analytics page": { type: "visit_analytics", target: 1, route: "/analytics", actionLabel: "Go to Analytics" },
  "Check your credit balance": { type: "visit_credits", target: 1, route: "/credits", actionLabel: "Go to Credits" },
};

export function useTaskProgress() {
  const { user } = useAuth();
  const queryClient = useQueryClient();

  const incrementProgress = useCallback(
    async (progressType: string) => {
      if (!user) return;
      const { error } = await supabase.rpc("increment_task_progress", {
        _progress_type: progressType,
      });
      if (error) return;
      queryClient.invalidateQueries({ queryKey: ["task-progress"] });
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      queryClient.invalidateQueries({ queryKey: ["profile"] });
      queryClient.invalidateQueries({ queryKey: ["credit-transactions"] });
    },
    [user, queryClient]
  );

  return { incrementProgress };
}

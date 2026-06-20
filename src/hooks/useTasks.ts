import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { toast } from "@/hooks/use-toast";
import { TRACKABLE_TASKS } from "@/hooks/useTaskProgress";

interface TaskProgress {
  id: string;
  task_id: string;
  current_count: number;
  target_count: number;
  progress_type: string;
}

export function useTasks() {
  const { user } = useAuth();
  const queryClient = useQueryClient();

  const { data: tasks = [], isLoading } = useQuery({
    queryKey: ["tasks", user?.id],
    queryFn: async () => {
      if (!user) return [];
      const today = new Date().toISOString().split("T")[0];
      const { data, error } = await supabase
        .from("tasks")
        .select("*")
        .eq("user_id", user.id)
        .eq("generated_date", today)
        .order("created_at");
      if (error) throw error;
      if (data && data.length > 0) return data;

      // Generate daily tasks server-side (creates tasks + task_progress atomically)
      const { data: generated, error: genError } = await supabase.rpc("ensure_daily_tasks");
      if (genError) throw genError;
      return generated || [];
    },
    enabled: !!user,
  });

  // Fetch progress for all tasks today
  const { data: taskProgress = [] } = useQuery<TaskProgress[]>({
    queryKey: ["task-progress", user?.id],
    queryFn: async () => {
      if (!user) return [];
      const today = new Date().toISOString().split("T")[0];
      const { data, error } = await supabase
        .from("task_progress")
        .select("id, task_id, current_count, target_count, progress_type")
        .eq("user_id", user.id)
        .eq("tracked_date", today);
      if (error) throw error;
      return (data || []) as TaskProgress[];
    },
    enabled: !!user,
  });

  const getTaskProgress = (taskId: string): TaskProgress | undefined => {
    return taskProgress.find((p) => p.task_id === taskId);
  };

  const isTrackableTask = (title: string): boolean => {
    return !!TRACKABLE_TASKS[title];
  };

  const canComplete = (task: { id: string; title: string; is_completed: boolean }): boolean => {
    if (task.is_completed) return false;
    const trackable = TRACKABLE_TASKS[task.title];
    if (!trackable) return true; // off-site tasks can always be manually completed
    const progress = getTaskProgress(task.id);
    if (!progress) return false;
    return progress.current_count >= progress.target_count;
  };

  const completeTask = useMutation({
    mutationFn: async (taskId: string) => {
      if (!user) throw new Error("Not authenticated");
      const task = tasks.find((t) => t.id === taskId);
      if (!task || task.is_completed) throw new Error("Task already completed");
      if (!canComplete(task)) throw new Error("Task progress not yet complete");

      const { error } = await supabase.rpc("complete_task", { _task_id: taskId });
      if (error) throw error;
      return task;
    },
    onSuccess: (task) => {
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      queryClient.invalidateQueries({ queryKey: ["task-progress"] });
      queryClient.invalidateQueries({ queryKey: ["profile"] });
      queryClient.invalidateQueries({ queryKey: ["credit-transactions"] });
      toast({
        title: "Task Completed! 🎉",
        description: `You earned ${task.credits_reward} credits!`,
      });
    },
    onError: (error) => {
      toast({
        title: "Cannot Complete",
        description: error.message,
        variant: "destructive",
      });
    },
  });

  const completedCount = tasks.filter((t) => t.is_completed).length;
  const totalCreditsToday = tasks.filter((t) => t.is_completed).reduce((sum, t) => sum + t.credits_reward, 0);

  return {
    tasks,
    isLoading,
    completeTask,
    completedCount,
    totalCreditsToday,
    getTaskProgress,
    isTrackableTask,
    canComplete,
  };
}

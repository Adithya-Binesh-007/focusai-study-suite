import { useEffect, useRef } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { useQueryClient } from "@tanstack/react-query";

export function useStreakTracker() {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  const tracked = useRef(false);

  useEffect(() => {
    if (!user || tracked.current) return;
    tracked.current = true;

    (async () => {
      const { error } = await supabase.rpc("track_daily_streak");
      if (!error) {
        queryClient.invalidateQueries({ queryKey: ["profile", user.id] });
        queryClient.invalidateQueries({ queryKey: ["credit-transactions"] });
      }
    })();
  }, [user, queryClient]);
}

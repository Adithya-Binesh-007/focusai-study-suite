import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { toast } from "@/hooks/use-toast";

export function useCredits() {
  const { user } = useAuth();
  const queryClient = useQueryClient();

  const { data: transactions = [] } = useQuery({
    queryKey: ["credit-transactions", user?.id],
    queryFn: async () => {
      if (!user) return [];
      const { data, error } = await supabase
        .from("credit_transactions")
        .select("*")
        .eq("user_id", user.id)
        .order("created_at", { ascending: false })
        .limit(50);
      if (error) throw error;
      return data;
    },
    enabled: !!user,
  });

  const upgrade = useMutation({
    mutationFn: async (upgradeType: "plus_5" | "plus_10") => {
      if (!user) throw new Error("Not authenticated");
      const { data, error } = await supabase.rpc("apply_daily_upgrade", {
        _upgrade_type: upgradeType,
      });
      if (error) throw error;
      const row = Array.isArray(data) ? data[0] : data;
      return { uploads: row?.uploads_added ?? 0, cost: row?.credits_spent ?? 0 };
    },
    onSuccess: ({ uploads }) => {
      queryClient.invalidateQueries({ queryKey: ["profile"] });
      queryClient.invalidateQueries({ queryKey: ["credit-transactions"] });
      toast({ title: "Upgrade Applied! ⚡", description: `+${uploads} AI uploads added for today` });
    },
    onError: (error) => {
      toast({ title: "Upgrade Failed", description: error.message, variant: "destructive" });
    },
  });

  return { transactions, upgrade };
}

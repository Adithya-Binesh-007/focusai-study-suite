
-- Profiles: restrict updates to display_name only
REVOKE UPDATE ON public.profiles FROM authenticated, anon;
GRANT UPDATE (display_name) ON public.profiles TO authenticated;

CREATE OR REPLACE FUNCTION public.profiles_guard_sensitive_columns()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF current_setting('role', true) <> 'service_role' THEN
    NEW.total_credits := OLD.total_credits;
    NEW.daily_uploads_remaining := OLD.daily_uploads_remaining;
    NEW.daily_uploads_base := OLD.daily_uploads_base;
    NEW.streak_count := OLD.streak_count;
    NEW.last_active_date := OLD.last_active_date;
    NEW.user_id := OLD.user_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS profiles_guard_sensitive ON public.profiles;
CREATE TRIGGER profiles_guard_sensitive
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.profiles_guard_sensitive_columns();

-- Credit transactions: no direct user writes
DROP POLICY IF EXISTS "Users can insert own transactions" ON public.credit_transactions;
REVOKE INSERT, UPDATE, DELETE ON public.credit_transactions FROM authenticated, anon;

-- Daily upgrades: no direct user writes
DROP POLICY IF EXISTS "Users can insert own upgrades" ON public.daily_upgrades;
REVOKE INSERT, UPDATE, DELETE ON public.daily_upgrades FROM authenticated, anon;

-- Tasks: prevent self-issued rewards / completions
DROP POLICY IF EXISTS "Users can update own tasks" ON public.tasks;
REVOKE UPDATE ON public.tasks FROM authenticated, anon;

CREATE OR REPLACE FUNCTION public.tasks_enforce_insert_defaults()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF current_setting('role', true) <> 'service_role' THEN
    NEW.is_completed := false;
    NEW.credits_reward := CASE NEW.difficulty
      WHEN 'easy'::task_difficulty THEN 5
      WHEN 'medium'::task_difficulty THEN 10
      WHEN 'difficult'::task_difficulty THEN 15
    END;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tasks_enforce_insert_defaults ON public.tasks;
CREATE TRIGGER tasks_enforce_insert_defaults
  BEFORE INSERT ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tasks_enforce_insert_defaults();

-- RPC: complete_task
CREATE OR REPLACE FUNCTION public.complete_task(_task_id uuid)
RETURNS TABLE (task_id uuid, credits_awarded integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_task public.tasks%ROWTYPE;
  v_required_progress RECORD;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;

  SELECT * INTO v_task FROM public.tasks
    WHERE id = _task_id AND user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF v_task.is_completed THEN RAISE EXCEPTION 'Task already completed'; END IF;

  SELECT current_count, target_count INTO v_required_progress
    FROM public.task_progress WHERE task_id = _task_id AND user_id = v_uid;
  IF FOUND AND v_required_progress.current_count < v_required_progress.target_count THEN
    RAISE EXCEPTION 'Task progress not yet complete';
  END IF;

  UPDATE public.tasks SET is_completed = true WHERE id = _task_id;
  UPDATE public.profiles SET total_credits = total_credits + v_task.credits_reward
    WHERE user_id = v_uid;
  INSERT INTO public.credit_transactions (user_id, amount, type, description)
    VALUES (v_uid, v_task.credits_reward, 'earned', 'Completed task: ' || v_task.title);

  task_id := _task_id;
  credits_awarded := v_task.credits_reward;
  RETURN NEXT;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.complete_task(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid) TO authenticated;

-- RPC: apply_daily_upgrade
CREATE OR REPLACE FUNCTION public.apply_daily_upgrade(_upgrade_type upgrade_type)
RETURNS TABLE (uploads_added integer, credits_spent integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_cost integer;
  v_uploads integer;
  v_today date := CURRENT_DATE;
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF _upgrade_type = 'plus_5' THEN v_cost := 50; v_uploads := 5;
  ELSIF _upgrade_type = 'plus_10' THEN v_cost := 100; v_uploads := 10;
  ELSE RAISE EXCEPTION 'Invalid upgrade type'; END IF;

  IF EXISTS (SELECT 1 FROM public.daily_upgrades
             WHERE user_id = v_uid AND upgrade_type = _upgrade_type AND used_date = v_today) THEN
    RAISE EXCEPTION 'You already used this upgrade today';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE user_id = v_uid FOR UPDATE;
  IF NOT FOUND OR v_profile.total_credits < v_cost THEN
    RAISE EXCEPTION 'Not enough credits';
  END IF;

  UPDATE public.profiles
    SET total_credits = total_credits - v_cost,
        daily_uploads_remaining = daily_uploads_remaining + v_uploads
    WHERE user_id = v_uid;
  INSERT INTO public.daily_upgrades (user_id, upgrade_type, used_date)
    VALUES (v_uid, _upgrade_type, v_today);
  INSERT INTO public.credit_transactions (user_id, amount, type, description)
    VALUES (v_uid, -v_cost, 'spent', 'Upgraded: +' || v_uploads || ' AI uploads');

  uploads_added := v_uploads; credits_spent := v_cost;
  RETURN NEXT;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.apply_daily_upgrade(upgrade_type) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_daily_upgrade(upgrade_type) TO authenticated;

-- RPC: track_daily_streak
CREATE OR REPLACE FUNCTION public.track_daily_streak()
RETURNS TABLE (streak integer, bonus integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_today date := CURRENT_DATE;
  v_yesterday date := CURRENT_DATE - 1;
  v_new_streak integer;
  v_bonus integer := 0;
  v_milestones integer[] := ARRAY[3,7,14,21,30,50,75,100];
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT * INTO v_profile FROM public.profiles WHERE user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Profile missing'; END IF;
  IF v_profile.last_active_date = v_today THEN
    streak := v_profile.streak_count; bonus := 0; RETURN NEXT; RETURN;
  END IF;
  v_new_streak := CASE WHEN v_profile.last_active_date = v_yesterday
                       THEN v_profile.streak_count + 1 ELSE 1 END;
  IF v_new_streak = ANY (v_milestones) THEN v_bonus := 5; END IF;
  UPDATE public.profiles
    SET last_active_date = v_today,
        streak_count = v_new_streak,
        total_credits = total_credits + v_bonus
    WHERE user_id = v_uid;
  IF v_bonus > 0 THEN
    INSERT INTO public.credit_transactions (user_id, amount, type, description)
      VALUES (v_uid, v_bonus, 'earned', '🔥 ' || v_new_streak || '-day streak milestone reward!');
  END IF;
  streak := v_new_streak; bonus := v_bonus; RETURN NEXT;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.track_daily_streak() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.track_daily_streak() TO authenticated;

-- RPC: consume_upload
CREATE OR REPLACE FUNCTION public.consume_upload()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_remaining integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  UPDATE public.profiles
    SET daily_uploads_remaining = daily_uploads_remaining - 1
    WHERE user_id = v_uid AND daily_uploads_remaining > 0
    RETURNING daily_uploads_remaining INTO v_remaining;
  IF v_remaining IS NULL THEN RAISE EXCEPTION 'No uploads remaining'; END IF;
  RETURN v_remaining;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.consume_upload() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_upload() TO authenticated;

-- RPC: increment_task_progress
CREATE OR REPLACE FUNCTION public.increment_task_progress(_progress_type text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_today date := CURRENT_DATE;
  v_row RECORD;
  v_task public.tasks%ROWTYPE;
  v_new_count integer;
  v_meta_needed boolean := false;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  FOR v_row IN
    SELECT tp.id, tp.current_count, tp.target_count, tp.task_id
    FROM public.task_progress tp
    WHERE tp.user_id = v_uid AND tp.progress_type = _progress_type AND tp.tracked_date = v_today
  LOOP
    SELECT * INTO v_task FROM public.tasks WHERE id = v_row.task_id FOR UPDATE;
    IF v_task.is_completed THEN CONTINUE; END IF;
    v_new_count := LEAST(v_row.current_count + 1, v_row.target_count);
    UPDATE public.task_progress SET current_count = v_new_count WHERE id = v_row.id;
    IF v_new_count >= v_row.target_count THEN
      UPDATE public.tasks SET is_completed = true WHERE id = v_task.id;
      UPDATE public.profiles SET total_credits = total_credits + v_task.credits_reward
        WHERE user_id = v_uid;
      INSERT INTO public.credit_transactions (user_id, amount, type, description)
        VALUES (v_uid, v_task.credits_reward, 'earned', 'Completed task: ' || v_task.title);
      IF _progress_type <> 'complete_tasks' THEN v_meta_needed := true; END IF;
    END IF;
  END LOOP;
  IF v_meta_needed THEN PERFORM public.increment_task_progress('complete_tasks'); END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.increment_task_progress(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.increment_task_progress(text) TO authenticated;

-- has_role: restrict execute
REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) FROM PUBLIC, anon, authenticated;

-- Remove anon discoverability of internal tables
REVOKE SELECT ON public.profiles, public.tasks, public.task_progress, public.chat_messages,
                  public.credit_transactions, public.daily_upgrades, public.user_roles
  FROM anon;

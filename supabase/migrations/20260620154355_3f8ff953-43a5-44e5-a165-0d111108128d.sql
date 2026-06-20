
-- 1. Storage: owner-scoped policies on chat-uploads
DROP POLICY IF EXISTS "Public read access on chat uploads" ON storage.objects;

CREATE POLICY "Users can read own chat files"
ON storage.objects FOR SELECT
TO authenticated
USING (bucket_id = 'chat-uploads' AND (storage.foldername(name))[1] = auth.uid()::text);

CREATE POLICY "Users can update own chat files"
ON storage.objects FOR UPDATE
TO authenticated
USING (bucket_id = 'chat-uploads' AND (storage.foldername(name))[1] = auth.uid()::text)
WITH CHECK (bucket_id = 'chat-uploads' AND (storage.foldername(name))[1] = auth.uid()::text);

-- 2. Profiles: restrict UPDATE to display_name only via column-level grant.
--    The profiles_guard_sensitive trigger already protects sensitive columns, but we also
--    lock it at the grant layer so the API cannot even attempt to write them.
REVOKE UPDATE ON public.profiles FROM authenticated, anon;
GRANT UPDATE (display_name, updated_at) ON public.profiles TO authenticated;

-- 3. Tasks: remove direct user write access. Daily tasks are generated server-side; completion via RPC.
DROP POLICY IF EXISTS "Users can insert own tasks" ON public.tasks;
DROP POLICY IF EXISTS "Users can delete own tasks" ON public.tasks;
REVOKE INSERT, UPDATE, DELETE ON public.tasks FROM authenticated, anon;

-- 4. Task progress: writes only through SECURITY DEFINER RPC
DROP POLICY IF EXISTS "Users can insert own progress" ON public.task_progress;
DROP POLICY IF EXISTS "Users can update own progress" ON public.task_progress;
REVOKE INSERT, UPDATE, DELETE ON public.task_progress FROM authenticated, anon;

-- 5. Revoke broad anon access (GraphQL linter findings)
REVOKE ALL ON public.profiles FROM anon;
REVOKE ALL ON public.tasks FROM anon;
REVOKE ALL ON public.task_progress FROM anon;
REVOKE ALL ON public.chat_messages FROM anon;
REVOKE ALL ON public.credit_transactions FROM anon;
REVOKE ALL ON public.daily_upgrades FROM anon;
REVOKE ALL ON public.user_roles FROM anon;

-- 6. SECURITY DEFINER functions: revoke from anon (and PUBLIC); keep authenticated where needed
REVOKE ALL ON FUNCTION public.complete_task(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.apply_daily_upgrade(upgrade_type) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.track_daily_streak() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.consume_upload() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.increment_task_progress(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_role(uuid, app_role) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.complete_task(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_daily_upgrade(upgrade_type) TO authenticated;
GRANT EXECUTE ON FUNCTION public.track_daily_streak() TO authenticated;
GRANT EXECUTE ON FUNCTION public.consume_upload() TO authenticated;
GRANT EXECUTE ON FUNCTION public.increment_task_progress(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, app_role) TO authenticated;

-- 7. Server-side daily task generation (replaces client-side INSERT)
CREATE OR REPLACE FUNCTION public.ensure_daily_tasks()
RETURNS SETOF public.tasks
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_today date := CURRENT_DATE;
  v_count integer;
  v_onsite jsonb := '[
    {"title":"Ask AI 3 questions","description":"Use the AI Study Assistant to ask 3 study questions","progress_type":"ai_questions","target":3},
    {"title":"Use Exam Mode","description":"Switch to Exam Mode and practice with AI-generated questions","progress_type":"exam_mode_use","target":1},
    {"title":"Download AI notes as PDF","description":"Generate study notes with AI and download them as PDF","progress_type":"pdf_download","target":1},
    {"title":"Start a new AI conversation","description":"Begin a fresh conversation with the AI assistant","progress_type":"new_conversation","target":1},
    {"title":"Upload a photo to AI","description":"Upload a study photo and ask the AI to analyze it","progress_type":"photo_upload","target":1},
    {"title":"Complete 5 other tasks","description":"Complete at least 5 other daily tasks today","progress_type":"complete_tasks","target":5},
    {"title":"Visit the Analytics page","description":"Check your study analytics and progress","progress_type":"visit_analytics","target":1},
    {"title":"Check your credit balance","description":"Visit the Credits page and review your balance","progress_type":"visit_credits","target":1}
  ]'::jsonb;
  v_offsite jsonb := '[
    {"title":"Study for 30 minutes","description":"Focus on your weakest subject for 30 minutes"},
    {"title":"Read 10 pages","description":"Read 10 pages from your textbook"},
    {"title":"Solve 5 math problems","description":"Practice with 5 problems on paper"},
    {"title":"Revise yesterday''s notes","description":"Go through notes from your last study session"}
  ]'::jsonb;
  v_pool jsonb;
  v_chosen jsonb := '[]'::jsonb;
  v_difficulties text[] := ARRAY['easy','easy','easy','easy','medium','medium','medium','medium','difficult','difficult'];
  v_reward integer;
  v_diff text;
  v_item jsonb;
  v_new_task_id uuid;
  i integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;

  SELECT COUNT(*) INTO v_count FROM public.tasks
    WHERE user_id = v_uid AND generated_date = v_today;
  IF v_count > 0 THEN
    RETURN QUERY SELECT * FROM public.tasks WHERE user_id = v_uid AND generated_date = v_today ORDER BY created_at;
    RETURN;
  END IF;

  -- pick 7 onsite + 3 offsite
  SELECT jsonb_agg(elem) INTO v_chosen FROM (
    SELECT elem FROM jsonb_array_elements(v_onsite) elem ORDER BY random() LIMIT 7
  ) s;
  SELECT v_chosen || COALESCE(jsonb_agg(elem), '[]'::jsonb) INTO v_chosen FROM (
    SELECT elem FROM jsonb_array_elements(v_offsite) elem ORDER BY random() LIMIT 3
  ) s;
  SELECT jsonb_agg(elem ORDER BY random()) INTO v_chosen FROM jsonb_array_elements(v_chosen) elem;

  -- shuffle difficulties
  v_difficulties := ARRAY(SELECT unnest(v_difficulties) ORDER BY random());

  FOR i IN 0..9 LOOP
    v_item := v_chosen->i;
    v_diff := v_difficulties[i+1];
    v_reward := CASE v_diff WHEN 'easy' THEN 5 WHEN 'medium' THEN 10 ELSE 15 END;

    INSERT INTO public.tasks (user_id, title, description, difficulty, credits_reward, is_completed, generated_date)
    VALUES (v_uid, v_item->>'title', v_item->>'description', v_diff::task_difficulty, v_reward, false, v_today)
    RETURNING id INTO v_new_task_id;

    IF v_item ? 'progress_type' THEN
      INSERT INTO public.task_progress (user_id, task_id, current_count, target_count, progress_type, tracked_date)
      VALUES (v_uid, v_new_task_id, 0, (v_item->>'target')::integer, v_item->>'progress_type', v_today);
    END IF;
  END LOOP;

  RETURN QUERY SELECT * FROM public.tasks WHERE user_id = v_uid AND generated_date = v_today ORDER BY created_at;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_daily_tasks() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_daily_tasks() TO authenticated;

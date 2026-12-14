-- Server-side access and catalog for the imported chemistry question bank.
create or replace function public.app_has_access(p_uid bigint, p_lesson_id text)
returns boolean language sql stable security definer set search_path = public as $fn$
  select exists (select 1 from public.staff where user_id = p_uid)
      or exists (select 1 from public.entitlements where user_id = p_uid and plan in ('premium', 'basic', 'package'))
      or exists (select 1 from public.lesson_media where lesson_id = p_lesson_id and is_free)
      or (p_lesson_id like 'bank_chem_%' and exists (select 1 from public.test_bank where test_id = p_lesson_id));
$fn$;

create or replace function public.app_list_bank_tests(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_uid bigint := public.app_uid(p_token); v_rows jsonb;
begin
  if v_uid is null then return jsonb_build_object('error','session'); end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'test_id',test_id,'title',title,'minutes',minutes,
    'question_count',jsonb_array_length(public_json),
    'topic',split_part(title,' — ',1)
  ) order by title),'[]'::jsonb)
  into v_rows from public.test_bank b
  where test_id like 'bank_chem_%'
    and jsonb_array_length(public_json)=40 and jsonb_array_length(key_json)=40
    and not exists(select 1 from jsonb_array_elements(key_json) k where k->>'kind'='multi' and jsonb_array_length(coalesce(k->'ans_all','[]'::jsonb))>3);
  return v_rows;
end;
$fn$;

create or replace function public.app_submit_test(p_token text, p_attempt_id bigint, p_answers jsonb)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
  v_uid bigint := public.app_uid(p_token);
  v_att public.test_attempts%rowtype;
  v_key jsonb;
  v_n int; v_i int; v_j int; k jsonb; v_kind text; v_ans jsonb;
  v_pts int; v_w int; v_c int; v_s int; v_wr int; v_cor jsonb;
  v_x jsonb; v_val jsonb; v_total int := 0; v_max int := 0; v_raw_max int := 0;
  v_det jsonb := '[]'::jsonb;
begin
  if v_uid is null then return jsonb_build_object('error','session'); end if;
  select * into v_att from public.test_attempts where id=p_attempt_id and user_id=v_uid;
  if not found then return jsonb_build_object('error','attempt'); end if;
  if v_att.finished_at is not null then return jsonb_build_object('error','done'); end if;
  select key_json into v_key from public.test_bank where test_id=v_att.test_id;
  if v_key is null then return jsonb_build_object('error','missing'); end if;
  if p_answers is null or jsonb_typeof(p_answers)<>'array' then p_answers:='[]'::jsonb; end if;
  v_n:=jsonb_array_length(v_key);
  for v_i in 0..v_n-1 loop
    k:=v_key->v_i; v_kind:=k->>'kind'; v_ans:=coalesce(p_answers->v_i,'null'::jsonb); v_pts:=0;
    if v_kind in ('single','context') then
      v_w:=1; if jsonb_typeof(v_ans)='number' and (v_ans#>>'{}')::int=(k->>'ans')::int then v_pts:=1; end if; v_cor:=k->'ans';
    elsif v_kind='multi' then
      v_w:=2; v_cor:=k->'ans_all'; v_c:=jsonb_array_length(v_cor); v_s:=0; v_wr:=0;
      if jsonb_typeof(v_ans)='array' then for v_x in select distinct value from jsonb_array_elements(v_ans) loop if v_cor@>jsonb_build_array(v_x) then v_s:=v_s+1; else v_wr:=v_wr+1; end if; end loop; end if;
      v_pts:=public.multi_score(v_c,v_s,v_wr);
    else
      v_w:=2; v_cor:=k->'ans'; v_c:=jsonb_array_length(v_cor); v_s:=0; v_wr:=0;
      if jsonb_typeof(v_ans)='object' then for v_j in 0..v_c-1 loop v_val:=v_ans->(v_j::text); if v_val is not null and jsonb_typeof(v_val)='number' then if v_val=(v_cor->v_j) then v_s:=v_s+1; else v_wr:=v_wr+1; end if; end if; end loop; end if;
      v_pts:=public.multi_score(v_c,v_s,v_wr);
    end if;
    v_total:=v_total+v_pts; v_max:=v_max+v_w;
    v_det:=v_det||jsonb_build_array(jsonb_build_object('kind',v_kind,'pts',v_pts,'w',v_w,'correct',v_cor,'exp',k->'exp'));
  end loop;
  v_raw_max:=v_max;
  if v_att.test_id like 'bank_chem_%' then
    v_total:=case when v_raw_max>0 then round(v_total::numeric*50/v_raw_max)::int else 0 end;
    v_max:=50;
  end if;
  update public.test_attempts set finished_at=now(),answers=p_answers,points=v_total,max_points=v_max where id=p_attempt_id;
  return jsonb_build_object('points',v_total,'max',v_max,'details',v_det);
end;
$fn$;

grant execute on function public.app_list_bank_tests(text) to anon, authenticated;

create or replace function public.app_login_auth()
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_auth uuid := auth.uid(); v_id bigint; v_tok text;
begin
  if v_auth is null then return jsonb_build_object('error','auth'); end if;
  select id into v_id from public.users where auth_id=v_auth;
  if v_id is null then return jsonb_build_object('error','user'); end if;
  insert into public.app_sessions(user_id) values(v_id) returning token into v_tok;
  return jsonb_build_object('token',v_tok,'user',public.app_user_json(v_id));
end;
$fn$;
grant execute on function public.app_login_auth() to authenticated;

-- Verified JWTs carry a session_id. A recent sign-in on a different phone cannot authorize
-- deletion from an older session, and refreshing an access token does not reset this timestamp.
create function public.recent_deletion_session() returns boolean language sql stable security definer set search_path = '' as $$
 select exists(select 1 from auth.sessions s where s.id=nullif(auth.jwt()->>'session_id','')::uuid and s.user_id=auth.uid() and s.created_at>=now()-interval '10 minutes')
$$;
revoke all on function public.recent_deletion_session() from public,anon,authenticated;
grant execute on function public.recent_deletion_session() to authenticated;

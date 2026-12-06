-- Mail and Messages address the recipient on the iPhone. Only the existing
-- single-use invitation and its parent approval state live on the server.
create function public.prepare_parent_invitation(p_family_id uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    actor tw_private.members;
    invite tw_private.invites;
    family tw_private.families;
    entropy bytea;
    code text := '';
    generated text;
begin
    if p_request_id is null then raise exception 'An invitation request is required'; end if;
    select * into strict family from tw_private.families where id = p_family_id for update;
    actor := tw_private.parent(p_family_id);
    if family.parent_departed or (select count(*) from tw_private.members
        where family_id = p_family_id and role = 'parent' and ended_at is null) >= 2 then
        raise exception 'A co-parent invitation is unavailable for this family';
    end if;

    -- A retry returns the same code without storing its plaintext. The request
    -- UUID alone cannot produce the code without the private HMAC key.
    entropy := tw_private.code_digest('parent-invite:' || p_family_id || ':' || actor.id || ':' || p_request_id);
    for i in 0..11 loop
        code := code || substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + get_byte(entropy, i) % 32, 1);
    end loop;
    select * into invite from tw_private.invites where digest = tw_private.code_digest(code);
    if found then
        if invite.family_id <> p_family_id or invite.issuer <> actor.id or invite.role <> 'parent' or
           invite.status <> 'open' or invite.expires_at <= now() then
            raise exception 'This invitation was claimed, replaced or expired. Check Family for requests.';
        end if;
    else
        -- Delegate issuance, hourly limits and seat checks to the same command
        -- used by existing clients. Substitute the replayable digest atomically.
        generated := public.issue_invite(p_family_id, 'parent');
        update tw_private.invites set digest = tw_private.code_digest(code)
        where digest = tw_private.code_digest(generated) and issuer = actor.id returning * into strict invite;
        -- A new recipient or explicit replacement retires previous unclaimed
        -- parent codes. Claims awaiting an identity check remain with the parent.
        update tw_private.invites set status = 'cancelled'
        where family_id = p_family_id and issuer = actor.id and role = 'parent' and status = 'open' and id <> invite.id;
    end if;
    return jsonb_build_object('code', code, 'id', invite.id, 'expires_at', invite.expires_at);
end $$;
revoke all on function public.prepare_parent_invitation(uuid, uuid) from public, anon, authenticated;
grant execute on function public.prepare_parent_invitation(uuid, uuid) to authenticated;

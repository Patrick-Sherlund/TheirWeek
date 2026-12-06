-- Missing phase markers identify earlier, Monday-based 2–2–3 agreements.
alter table tw_private.records add constraint custody_rotation_phase_boolean
    check (case when kind = 'proposal' and payload->>'type' = 'cycle'
        then jsonb_typeof((payload->>'cycle')::jsonb->'startsAtFirstBlock') in ('boolean', 'null')
        else true end);

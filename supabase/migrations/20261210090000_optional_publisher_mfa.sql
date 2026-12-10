-- Optional MFA: active Publisher membership remains authoritative.
-- Existing RLS, grants, confirmation, locking, audit and publication checks remain unchanged.
begin;

create or replace function private.is_active_publisher()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_editorial_role('publisher')
$$;

create or replace function public.transition_story_status(
  target_story_id uuid,
  new_status text,
  expected_lock_version integer,
  requested_published_at timestamptz default null,
  confirmed boolean default false
)
returns table (
  story_id uuid,
  status text,
  published_at timestamptz,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_story public.stories%rowtype;
  editorial_role text;
  actor_id uuid;
  next_published_at timestamptz;
  next_published_by uuid;
  next_archived_at timestamptz;
  next_archived_by uuid;
begin
  actor_id := auth.uid();
  editorial_role := private.current_editorial_role();

  if actor_id is null or editorial_role is null then
    raise exception 'Editorial membership required' using errcode = '42501';
  end if;

  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if new_status not in ('draft', 'needs_review', 'approved', 'published', 'archived') then
    raise exception 'Unsupported Story status' using errcode = '22023';
  end if;

  select s.*
  into current_story
  from public.stories as s
  where s.id = target_story_id
  for update;

  if not found then
    raise exception 'Story not found' using errcode = 'P0002';
  end if;

  if current_story.deleted_at is not null then
    raise exception 'A soft-deleted Story must be restored before transition'
      using errcode = '55000';
  end if;

  if current_story.lock_version <> expected_lock_version then
    raise exception 'Story was changed by another editor'
      using errcode = '40001';
  end if;

  if current_story.status = new_status then
    raise exception 'Story is already in the requested status'
      using errcode = '22023';
  end if;

  if new_status <> 'published' and requested_published_at is not null then
    raise exception 'Publication time is accepted only when publishing'
      using errcode = '22023';
  end if;

  if current_story.status = 'draft' and new_status = 'needs_review' then
    if editorial_role = 'contributor' and current_story.created_by is distinct from actor_id then
      raise exception 'Contributors may submit only their own Stories'
        using errcode = '42501';
    end if;
  elsif current_story.status = 'needs_review' and new_status = 'draft' then
    if editorial_role = 'contributor' and current_story.created_by is distinct from actor_id then
      raise exception 'Contributors may withdraw only their own Stories'
        using errcode = '42501';
    end if;
  elsif current_story.status = 'needs_review' and new_status = 'approved' then
    if not private.has_editorial_role('editor') then
      raise exception 'Editor role required' using errcode = '42501';
    end if;
  elsif current_story.status = 'approved' and new_status = 'needs_review' then
    if not private.has_editorial_role('editor') then
      raise exception 'Editor role required' using errcode = '42501';
    end if;
  elsif current_story.status = 'approved' and new_status = 'published' then
    if not private.is_active_publisher() or confirmed is not true then
      raise exception 'Confirmed Publisher session required'
        using errcode = '42501';
    end if;
  elsif current_story.status = 'published' and new_status = 'approved' then
    if not private.is_active_publisher() or confirmed is not true then
      raise exception 'Confirmed Publisher session required'
        using errcode = '42501';
    end if;
  elsif new_status = 'archived' and current_story.status <> 'archived' then
    if not private.is_active_publisher() or confirmed is not true then
      raise exception 'Confirmed Publisher session required'
        using errcode = '42501';
    end if;
  elsif current_story.status = 'archived' and new_status = 'approved' then
    if not private.is_active_publisher() or confirmed is not true then
      raise exception 'Confirmed Publisher session required'
        using errcode = '42501';
    end if;
  else
    raise exception 'Invalid Story transition from % to %', current_story.status, new_status
      using errcode = '22023';
  end if;

  if new_status = 'published' then
    if requested_published_at is null then
      raise exception 'Publication time is required' using errcode = '22023';
    end if;

    if pg_catalog.btrim(current_story.title) = ''
      or pg_catalog.btrim(current_story.slug) = ''
      or pg_catalog.btrim(current_story.summary) = ''
      or pg_catalog.btrim(current_story.body) = '' then
      raise exception 'Story title, slug, summary, and body are required'
        using errcode = '23514';
    end if;

    if (
      select pg_catalog.count(*)
      from public.story_sources as ss
      join public.sources as source on source.id = ss.source_id
      where ss.story_id = target_story_id
        and ss.is_primary
        and source.deleted_at is null
    ) <> 1 then
      raise exception 'Exactly one non-deleted primary Source is required'
        using errcode = '23514';
    end if;

    if exists (
      select 1
      from public.story_sources as ss
      join public.sources as source on source.id = ss.source_id
      left join public.source_private_details as details
        on details.source_id = source.id
      where ss.story_id = target_story_id
        and (
          source.deleted_at is not null
          or pg_catalog.lower(source.availability_status)
            in ('unavailable', 'removed')
          or details.source_id is null
          or details.rights_status not in (
            'permission_granted',
            'licensed',
            'public_domain',
            'fair_use',
            'cleared'
          )
        )
    ) then
      raise exception 'Every Story Source requires availability and cleared rights review'
        using errcode = '23514';
    end if;

    if (
      select pg_catalog.count(*)
      from public.story_places as sp
      join public.places as place on place.id = sp.place_id
      where sp.story_id = target_story_id
        and sp.is_primary
        and place.deleted_at is null
    ) <> 1 then
      raise exception 'Exactly one non-deleted primary Place is required'
        using errcode = '23514';
    end if;

    if exists (
      select 1
      from public.story_places as sp
      join public.places as place on place.id = sp.place_id
      where sp.story_id = target_story_id
        and (
          place.deleted_at is not null
          or place.location_precision is null
          or (
            place.location_precision = 'exact'
            and not place.is_verified
          )
        )
    ) then
      raise exception 'Every Story Place requires reviewed safe location precision'
        using errcode = '23514';
    end if;

    if not exists (
      select 1
      from public.story_themes as st
      join public.themes as theme on theme.id = st.theme_id
      where st.story_id = target_story_id
        and theme.is_active
        and theme.deleted_at is null
    ) then
      raise exception 'At least one active non-deleted Theme is required'
        using errcode = '23514';
    end if;
  end if;

  next_published_at := current_story.published_at;
  next_published_by := current_story.published_by;
  next_archived_at := current_story.archived_at;
  next_archived_by := current_story.archived_by;

  if new_status = 'published' then
    next_published_at := requested_published_at;
    next_published_by := actor_id;
    next_archived_at := null;
    next_archived_by := null;
  elsif new_status = 'archived' then
    next_archived_at := pg_catalog.now();
    next_archived_by := actor_id;
  elsif current_story.status in ('published', 'archived') then
    next_published_at := null;
    next_published_by := null;
    next_archived_at := null;
    next_archived_by := null;
  end if;

  perform private.set_editorial_audit_operation('transition');

  return query
  update public.stories as s
  set
    status = new_status,
    published_at = next_published_at,
    published_by = next_published_by,
    archived_at = next_archived_at,
    archived_by = next_archived_by
  where s.id = target_story_id
  returning s.id, s.status, s.published_at, s.lock_version;
end;
$$;

create or replace function public.soft_delete_entity(
  target_entity_type text,
  target_entity_id uuid,
  expected_lock_version integer,
  confirmed boolean default false
)
returns table (
  entity_type text,
  entity_id uuid,
  deleted_at timestamptz,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_lock_version integer;
  current_deleted_at timestamptz;
begin
  if not private.is_active_publisher() or confirmed is not true then
    raise exception 'Confirmed Publisher session required'
      using errcode = '42501';
  end if;

  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if target_entity_type = 'stories' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.stories as s
    where s.id = target_entity_id
    for update;
  elsif target_entity_type = 'sources' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.sources as s
    where s.id = target_entity_id
    for update;

    if exists (
      select 1
      from public.story_sources as ss
      where ss.source_id = target_entity_id
    ) then
      raise exception 'Remove Source relationships before soft deletion'
        using errcode = '23503';
    end if;
  elsif target_entity_type = 'places' then
    select p.lock_version, p.deleted_at
    into current_lock_version, current_deleted_at
    from public.places as p
    where p.id = target_entity_id
    for update;

    if exists (
      select 1
      from public.story_places as sp
      where sp.place_id = target_entity_id
    ) or exists (
      select 1
      from public.places as child
      where child.parent_place_id = target_entity_id
        and child.deleted_at is null
    ) then
      raise exception 'Remove Place relationships before soft deletion'
        using errcode = '23503';
    end if;
  elsif target_entity_type = 'themes' then
    select t.lock_version, t.deleted_at
    into current_lock_version, current_deleted_at
    from public.themes as t
    where t.id = target_entity_id
    for update;

    if exists (
      select 1
      from public.story_themes as st
      where st.theme_id = target_entity_id
    ) then
      raise exception 'Remove Theme relationships before soft deletion'
        using errcode = '23503';
    end if;
  else
    raise exception 'Unsupported soft-delete entity type'
      using errcode = '22023';
  end if;

  if current_lock_version is null then
    raise exception 'Entity not found' using errcode = 'P0002';
  end if;

  if current_deleted_at is not null then
    raise exception 'Entity is already soft-deleted' using errcode = '55000';
  end if;

  if current_lock_version <> expected_lock_version then
    raise exception 'Entity was changed by another editor'
      using errcode = '40001';
  end if;

  perform private.set_editorial_audit_operation('soft_delete');

  if target_entity_type = 'stories' then
    return query
    update public.stories as s
    set deleted_at = pg_catalog.now(), deleted_by = auth.uid()
    where s.id = target_entity_id
    returning 'stories'::text, s.id, s.deleted_at, s.lock_version;
  elsif target_entity_type = 'sources' then
    return query
    update public.sources as s
    set deleted_at = pg_catalog.now(), deleted_by = auth.uid()
    where s.id = target_entity_id
    returning 'sources'::text, s.id, s.deleted_at, s.lock_version;
  elsif target_entity_type = 'places' then
    return query
    update public.places as p
    set deleted_at = pg_catalog.now(), deleted_by = auth.uid()
    where p.id = target_entity_id
    returning 'places'::text, p.id, p.deleted_at, p.lock_version;
  else
    return query
    update public.themes as t
    set deleted_at = pg_catalog.now(), deleted_by = auth.uid()
    where t.id = target_entity_id
    returning 'themes'::text, t.id, t.deleted_at, t.lock_version;
  end if;
end;
$$;

create or replace function public.restore_soft_deleted_entity(
  target_entity_type text,
  target_entity_id uuid,
  expected_lock_version integer,
  confirmed boolean default false
)
returns table (
  entity_type text,
  entity_id uuid,
  deleted_at timestamptz,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_lock_version integer;
  current_deleted_at timestamptz;
  parent_deleted_at timestamptz;
begin
  if not private.is_active_publisher() or confirmed is not true then
    raise exception 'Confirmed Publisher session required'
      using errcode = '42501';
  end if;

  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if target_entity_type = 'stories' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.stories as s
    where s.id = target_entity_id
    for update;
  elsif target_entity_type = 'sources' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.sources as s
    where s.id = target_entity_id
    for update;
  elsif target_entity_type = 'places' then
    select p.lock_version, p.deleted_at, parent.deleted_at
    into current_lock_version, current_deleted_at, parent_deleted_at
    from public.places as p
    left join public.places as parent on parent.id = p.parent_place_id
    where p.id = target_entity_id
    for update of p;

    if parent_deleted_at is not null then
      raise exception 'Restore the parent Place first' using errcode = '23503';
    end if;
  elsif target_entity_type = 'themes' then
    select t.lock_version, t.deleted_at
    into current_lock_version, current_deleted_at
    from public.themes as t
    where t.id = target_entity_id
    for update;
  else
    raise exception 'Unsupported restore entity type' using errcode = '22023';
  end if;

  if current_lock_version is null then
    raise exception 'Entity not found' using errcode = 'P0002';
  end if;

  if current_deleted_at is null then
    raise exception 'Entity is not soft-deleted' using errcode = '55000';
  end if;

  if current_lock_version <> expected_lock_version then
    raise exception 'Entity was changed by another editor'
      using errcode = '40001';
  end if;

  perform private.set_editorial_audit_operation('restore');

  if target_entity_type = 'stories' then
    return query
    update public.stories as s
    set deleted_at = null, deleted_by = null
    where s.id = target_entity_id
    returning 'stories'::text, s.id, s.deleted_at, s.lock_version;
  elsif target_entity_type = 'sources' then
    return query
    update public.sources as s
    set deleted_at = null, deleted_by = null
    where s.id = target_entity_id
    returning 'sources'::text, s.id, s.deleted_at, s.lock_version;
  elsif target_entity_type = 'places' then
    return query
    update public.places as p
    set deleted_at = null, deleted_by = null
    where p.id = target_entity_id
    returning 'places'::text, p.id, p.deleted_at, p.lock_version;
  else
    return query
    update public.themes as t
    set deleted_at = null, deleted_by = null
    where t.id = target_entity_id
    returning 'themes'::text, t.id, t.deleted_at, t.lock_version;
  end if;
end;
$$;

create or replace function public.restore_editorial_revision(
  target_revision_id bigint,
  expected_lock_version integer,
  confirmed boolean default false
)
returns table (
  entity_type text,
  entity_id uuid,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  revision public.editorial_revisions%rowtype;
  snapshot jsonb;
  current_lock_version integer;
  current_deleted_at timestamptz;
begin
  if not private.is_active_publisher() or confirmed is not true then
    raise exception 'Confirmed Publisher session required'
      using errcode = '42501';
  end if;

  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  select er.*
  into revision
  from public.editorial_revisions as er
  where er.id = target_revision_id;

  if not found or revision.before_data is null then
    raise exception 'Restorable revision not found' using errcode = 'P0002';
  end if;

  snapshot := revision.before_data;

  if revision.entity_type = 'stories' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.stories as s
    where s.id = revision.entity_id
    for update;
  elsif revision.entity_type = 'sources' then
    select s.lock_version, s.deleted_at
    into current_lock_version, current_deleted_at
    from public.sources as s
    where s.id = revision.entity_id
    for update;
  elsif revision.entity_type = 'places' then
    select p.lock_version, p.deleted_at
    into current_lock_version, current_deleted_at
    from public.places as p
    where p.id = revision.entity_id
    for update;
  elsif revision.entity_type = 'themes' then
    select t.lock_version, t.deleted_at
    into current_lock_version, current_deleted_at
    from public.themes as t
    where t.id = revision.entity_id
    for update;
  elsif revision.entity_type = 'source_private_details' then
    select details.lock_version, source.deleted_at
    into current_lock_version, current_deleted_at
    from public.source_private_details as details
    join public.sources as source on source.id = details.source_id
    where details.source_id = revision.entity_id
    for update of details;
  else
    raise exception 'Revision type requires a relationship restore or is not restorable'
      using errcode = '22023';
  end if;

  if not found then
    raise exception 'Current entity not found' using errcode = 'P0002';
  end if;

  if current_deleted_at is not null then
    raise exception 'Restore the soft-deleted entity before restoring content'
      using errcode = '55000';
  end if;

  if current_lock_version <> expected_lock_version then
    raise exception 'Entity was changed by another editor'
      using errcode = '40001';
  end if;

  perform private.set_editorial_audit_operation('revision_restore');

  if revision.entity_type = 'stories' then
    return query
    update public.stories as s
    set
      title = snapshot ->> 'title',
      subtitle = snapshot ->> 'subtitle',
      slug = snapshot ->> 'slug',
      summary = snapshot ->> 'summary',
      body = snapshot ->> 'body',
      atlas_insight = snapshot ->> 'atlas_insight',
      original_language = snapshot ->> 'original_language',
      seo_title = snapshot ->> 'seo_title',
      seo_description = snapshot ->> 'seo_description',
      cover_image_url = snapshot ->> 'cover_image_url'
    where s.id = revision.entity_id
    returning 'stories'::text, s.id, s.lock_version;
  elsif revision.entity_type = 'sources' then
    return query
    update public.sources as s
    set
      source_type = snapshot ->> 'source_type',
      original_title = snapshot ->> 'original_title',
      source_url = snapshot ->> 'source_url',
      external_id = snapshot ->> 'external_id',
      publisher = snapshot ->> 'publisher',
      original_published_at = nullif(snapshot ->> 'original_published_at', '')::timestamptz,
      original_language = snapshot ->> 'original_language',
      original_description = snapshot ->> 'original_description',
      availability_status = snapshot ->> 'availability_status'
    where s.id = revision.entity_id
    returning 'sources'::text, s.id, s.lock_version;
  elsif revision.entity_type = 'places' then
    return query
    update public.places as p
    set
      name = snapshot ->> 'name',
      slug = snapshot ->> 'slug',
      place_type = snapshot ->> 'place_type',
      parent_place_id = nullif(snapshot ->> 'parent_place_id', '')::uuid,
      country_code = snapshot ->> 'country_code',
      latitude = nullif(snapshot ->> 'latitude', '')::numeric,
      longitude = nullif(snapshot ->> 'longitude', '')::numeric,
      location_precision = snapshot ->> 'location_precision',
      is_verified = (snapshot ->> 'is_verified')::boolean
    where p.id = revision.entity_id
    returning 'places'::text, p.id, p.lock_version;
  elsif revision.entity_type = 'themes' then
    return query
    update public.themes as t
    set
      name = snapshot ->> 'name',
      slug = snapshot ->> 'slug',
      description = snapshot ->> 'description',
      theme_group = snapshot ->> 'theme_group',
      is_active = (snapshot ->> 'is_active')::boolean
    where t.id = revision.entity_id
    returning 'themes'::text, t.id, t.lock_version;
  else
    return query
    update public.source_private_details as details
    set
      raw_transcript = snapshot ->> 'raw_transcript',
      cleaned_transcript = snapshot ->> 'cleaned_transcript',
      transcript_quality = snapshot ->> 'transcript_quality',
      processing_status = snapshot ->> 'processing_status',
      rights_status = snapshot ->> 'rights_status',
      rights_note = snapshot ->> 'rights_note',
      internal_note = snapshot ->> 'internal_note'
    where details.source_id = revision.entity_id
    returning 'source_private_details'::text, details.source_id, details.lock_version;
  end if;
end;
$$;

create or replace function public.restore_relationship_revision(
  target_revision_id bigint,
  confirmed boolean default false
)
returns table (
  entity_type text,
  entity_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  revision public.editorial_revisions%rowtype;
  snapshot jsonb;
begin
  if not private.is_active_publisher() or confirmed is not true then
    raise exception 'Confirmed Publisher session required'
      using errcode = '42501';
  end if;

  select er.*
  into revision
  from public.editorial_revisions as er
  where er.id = target_revision_id
    and er.operation = 'relationship_delete'
    and er.entity_type in ('story_places', 'story_themes', 'story_sources');

  if not found or revision.before_data is null then
    raise exception 'Deleted relationship revision not found'
      using errcode = 'P0002';
  end if;

  snapshot := revision.before_data;

  if not exists (
    select 1
    from public.stories as s
    where s.id = revision.entity_id
      and s.deleted_at is null
  ) then
    raise exception 'Restore the Story before restoring its relationship'
      using errcode = '23503';
  end if;

  perform private.set_editorial_audit_operation('relationship_restore');

  if revision.entity_type = 'story_places' then
    if not exists (
      select 1 from public.places as p
      where p.id = (snapshot ->> 'place_id')::uuid
        and p.deleted_at is null
    ) then
      raise exception 'Related Place is unavailable' using errcode = '23503';
    end if;

    insert into public.story_places (
      story_id,
      place_id,
      is_primary,
      relationship_type,
      display_order
    )
    values (
      (snapshot ->> 'story_id')::uuid,
      (snapshot ->> 'place_id')::uuid,
      (snapshot ->> 'is_primary')::boolean,
      snapshot ->> 'relationship_type',
      (snapshot ->> 'display_order')::integer
    );
  elsif revision.entity_type = 'story_themes' then
    if not exists (
      select 1 from public.themes as t
      where t.id = (snapshot ->> 'theme_id')::uuid
        and t.deleted_at is null
    ) then
      raise exception 'Related Theme is unavailable' using errcode = '23503';
    end if;

    insert into public.story_themes (
      story_id,
      theme_id,
      relevance,
      display_order
    )
    values (
      (snapshot ->> 'story_id')::uuid,
      (snapshot ->> 'theme_id')::uuid,
      snapshot ->> 'relevance',
      (snapshot ->> 'display_order')::integer
    );
  else
    if not exists (
      select 1 from public.sources as s
      where s.id = (snapshot ->> 'source_id')::uuid
        and s.deleted_at is null
    ) then
      raise exception 'Related Source is unavailable' using errcode = '23503';
    end if;

    insert into public.story_sources (
      story_id,
      source_id,
      is_primary,
      source_role,
      display_order
    )
    values (
      (snapshot ->> 'story_id')::uuid,
      (snapshot ->> 'source_id')::uuid,
      (snapshot ->> 'is_primary')::boolean,
      snapshot ->> 'source_role',
      (snapshot ->> 'display_order')::integer
    );
  end if;

  return query select revision.entity_type, revision.entity_id;
end;
$$;

create or replace function public.set_theme_active(
  target_theme_id uuid,
  active boolean,
  expected_lock_version integer,
  confirmed boolean default false
)
returns table (
  theme_id uuid,
  is_active boolean,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_theme public.themes%rowtype;
begin
  if not private.has_editorial_role('editor') then
    raise exception 'Editor role required' using errcode = '42501';
  end if;

  select t.*
  into current_theme
  from public.themes as t
  where t.id = target_theme_id
  for update;

  if not found then
    raise exception 'Theme not found' using errcode = 'P0002';
  end if;

  if current_theme.deleted_at is not null then
    raise exception 'Restore the soft-deleted Theme first' using errcode = '55000';
  end if;

  if current_theme.lock_version <> expected_lock_version then
    raise exception 'Theme was changed by another editor' using errcode = '40001';
  end if;

  if current_theme.is_active = active then
    raise exception 'Theme already has the requested active state'
      using errcode = '22023';
  end if;

  if active and (
    not private.is_active_publisher()
    or confirmed is not true
  ) then
    raise exception 'Confirmed Publisher session required for restoration'
      using errcode = '42501';
  end if;

  if active then
    perform private.set_editorial_audit_operation('restore');
  end if;

  return query
  update public.themes as t
  set is_active = active
  where t.id = target_theme_id
  returning t.id, t.is_active, t.lock_version;
end;
$$;

create or replace function public.update_editorial_entity(
  target_entity_type text,
  target_entity_id uuid,
  expected_lock_version integer,
  changes jsonb,
  confirmed boolean default false
)
returns table (
  entity_type text,
  entity_id uuid,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_story public.stories%rowtype;
  current_source public.sources%rowtype;
  current_place public.places%rowtype;
  current_theme public.themes%rowtype;
begin
  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if changes is null
    or pg_catalog.jsonb_typeof(changes) <> 'object'
    or changes = '{}'::jsonb then
    raise exception 'Changes must be a non-empty JSON object' using errcode = '22023';
  end if;

  if target_entity_type = 'stories' then
    select s.* into current_story
    from public.stories as s
    where s.id = target_entity_id
    for update;

    if not found then
      raise exception 'Story not found' using errcode = 'P0002';
    end if;

    if not private.can_update_story(target_entity_id) then
      raise exception 'Story update is not permitted' using errcode = '42501';
    end if;

    if current_story.status = 'published'
      and (
        not private.is_active_publisher()
        or confirmed is not true
      ) then
      raise exception 'Confirmed Publisher session required for published Story edits'
        using errcode = '42501';
    end if;

    if current_story.lock_version <> expected_lock_version then
      raise exception 'Story was changed by another editor' using errcode = '40001';
    end if;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(changes) as key_name
      where key_name not in (
        'title', 'subtitle', 'slug', 'summary', 'body', 'atlas_insight',
        'original_language', 'seo_title', 'seo_description', 'cover_image_url'
      )
    ) then
      raise exception 'Story changes contain protected or unsupported fields'
        using errcode = '22023';
    end if;

    return query
    update public.stories as s
    set
      title = case when changes ? 'title' then changes ->> 'title' else s.title end,
      subtitle = case when changes ? 'subtitle' then changes ->> 'subtitle' else s.subtitle end,
      slug = case when changes ? 'slug' then changes ->> 'slug' else s.slug end,
      summary = case when changes ? 'summary' then changes ->> 'summary' else s.summary end,
      body = case when changes ? 'body' then changes ->> 'body' else s.body end,
      atlas_insight = case when changes ? 'atlas_insight' then changes ->> 'atlas_insight' else s.atlas_insight end,
      original_language = case when changes ? 'original_language' then changes ->> 'original_language' else s.original_language end,
      seo_title = case when changes ? 'seo_title' then changes ->> 'seo_title' else s.seo_title end,
      seo_description = case when changes ? 'seo_description' then changes ->> 'seo_description' else s.seo_description end,
      cover_image_url = case when changes ? 'cover_image_url' then changes ->> 'cover_image_url' else s.cover_image_url end
    where s.id = target_entity_id
    returning 'stories'::text, s.id, s.lock_version;
  elsif target_entity_type = 'sources' then
    select s.* into current_source
    from public.sources as s
    where s.id = target_entity_id
    for update;

    if not found then
      raise exception 'Source not found' using errcode = 'P0002';
    end if;

    if not private.can_update_source(target_entity_id) then
      raise exception 'Source update is not permitted' using errcode = '42501';
    end if;

    if private.source_requires_publication_assurance(target_entity_id)
      and (
        not private.is_active_publisher()
        or confirmed is not true
      ) then
      raise exception 'Confirmed Publisher session required for public Source edits'
        using errcode = '42501';
    end if;

    if current_source.lock_version <> expected_lock_version then
      raise exception 'Source was changed by another editor' using errcode = '40001';
    end if;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(changes) as key_name
      where key_name not in (
        'source_type', 'original_title', 'source_url', 'external_id',
        'publisher', 'original_published_at', 'original_language',
        'original_description', 'availability_status'
      )
    ) then
      raise exception 'Source changes contain private or unsupported fields'
        using errcode = '22023';
    end if;

    return query
    update public.sources as s
    set
      source_type = case when changes ? 'source_type' then changes ->> 'source_type' else s.source_type end,
      original_title = case when changes ? 'original_title' then changes ->> 'original_title' else s.original_title end,
      source_url = case when changes ? 'source_url' then changes ->> 'source_url' else s.source_url end,
      external_id = case when changes ? 'external_id' then changes ->> 'external_id' else s.external_id end,
      publisher = case when changes ? 'publisher' then changes ->> 'publisher' else s.publisher end,
      original_published_at = case when changes ? 'original_published_at' then nullif(changes ->> 'original_published_at', '')::timestamptz else s.original_published_at end,
      original_language = case when changes ? 'original_language' then changes ->> 'original_language' else s.original_language end,
      original_description = case when changes ? 'original_description' then changes ->> 'original_description' else s.original_description end,
      availability_status = case when changes ? 'availability_status' then changes ->> 'availability_status' else s.availability_status end
    where s.id = target_entity_id
    returning 'sources'::text, s.id, s.lock_version;
  elsif target_entity_type = 'places' then
    if not private.has_editorial_role('editor') then
      raise exception 'Editor role required' using errcode = '42501';
    end if;

    select p.* into current_place
    from public.places as p
    where p.id = target_entity_id
    for update;

    if not found then
      raise exception 'Place not found' using errcode = 'P0002';
    end if;

    if current_place.deleted_at is not null then
      raise exception 'Restore the soft-deleted Place before editing'
        using errcode = '55000';
    end if;

    if current_place.lock_version <> expected_lock_version then
      raise exception 'Place was changed by another editor' using errcode = '40001';
    end if;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(changes) as key_name
      where key_name not in (
        'name', 'slug', 'place_type', 'parent_place_id', 'country_code',
        'latitude', 'longitude', 'location_precision', 'is_verified'
      )
    ) then
      raise exception 'Place changes contain protected or unsupported fields'
        using errcode = '22023';
    end if;

    return query
    update public.places as p
    set
      name = case when changes ? 'name' then changes ->> 'name' else p.name end,
      slug = case when changes ? 'slug' then changes ->> 'slug' else p.slug end,
      place_type = case when changes ? 'place_type' then changes ->> 'place_type' else p.place_type end,
      parent_place_id = case when changes ? 'parent_place_id' then nullif(changes ->> 'parent_place_id', '')::uuid else p.parent_place_id end,
      country_code = case when changes ? 'country_code' then changes ->> 'country_code' else p.country_code end,
      latitude = case when changes ? 'latitude' then nullif(changes ->> 'latitude', '')::numeric else p.latitude end,
      longitude = case when changes ? 'longitude' then nullif(changes ->> 'longitude', '')::numeric else p.longitude end,
      location_precision = case when changes ? 'location_precision' then changes ->> 'location_precision' else p.location_precision end,
      is_verified = case when changes ? 'is_verified' then (changes ->> 'is_verified')::boolean else p.is_verified end
    where p.id = target_entity_id
    returning 'places'::text, p.id, p.lock_version;
  elsif target_entity_type = 'themes' then
    if not private.has_editorial_role('editor') then
      raise exception 'Editor role required' using errcode = '42501';
    end if;

    select t.* into current_theme
    from public.themes as t
    where t.id = target_entity_id
    for update;

    if not found then
      raise exception 'Theme not found' using errcode = 'P0002';
    end if;

    if current_theme.deleted_at is not null then
      raise exception 'Restore the soft-deleted Theme before editing'
        using errcode = '55000';
    end if;

    if current_theme.lock_version <> expected_lock_version then
      raise exception 'Theme was changed by another editor' using errcode = '40001';
    end if;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(changes) as key_name
      where key_name not in ('name', 'slug', 'description', 'theme_group')
    ) then
      raise exception 'Theme changes contain protected or unsupported fields'
        using errcode = '22023';
    end if;

    return query
    update public.themes as t
    set
      name = case when changes ? 'name' then changes ->> 'name' else t.name end,
      slug = case when changes ? 'slug' then changes ->> 'slug' else t.slug end,
      description = case when changes ? 'description' then changes ->> 'description' else t.description end,
      theme_group = case when changes ? 'theme_group' then changes ->> 'theme_group' else t.theme_group end
    where t.id = target_entity_id
    returning 'themes'::text, t.id, t.lock_version;
  else
    raise exception 'Unsupported editorial entity type' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.update_source_private_details(
  target_source_id uuid,
  expected_lock_version integer,
  changes jsonb,
  confirmed boolean default false
)
returns table (
  source_id uuid,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_details public.source_private_details%rowtype;
begin
  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if changes is null
    or pg_catalog.jsonb_typeof(changes) <> 'object'
    or changes = '{}'::jsonb then
    raise exception 'Changes must be a non-empty JSON object' using errcode = '22023';
  end if;

  if not private.can_update_source(target_source_id) then
    raise exception 'Private Source update is not permitted' using errcode = '42501';
  end if;

  if private.source_requires_publication_assurance(target_source_id)
    and (
      not private.is_active_publisher()
      or confirmed is not true
    ) then
    raise exception 'Confirmed Publisher session required for public Source review changes'
      using errcode = '42501';
  end if;

  select details.* into current_details
  from public.source_private_details as details
  where details.source_id = target_source_id
  for update;

  if not found then
    raise exception 'Private Source details not found' using errcode = 'P0002';
  end if;

  if current_details.lock_version <> expected_lock_version then
    raise exception 'Private Source details were changed by another editor'
      using errcode = '40001';
  end if;

  if exists (
    select 1
    from pg_catalog.jsonb_object_keys(changes) as key_name
    where key_name not in (
      'raw_transcript', 'cleaned_transcript', 'transcript_quality',
      'processing_status', 'rights_status', 'rights_note', 'internal_note'
    )
  ) then
    raise exception 'Private Source changes contain protected or unsupported fields'
      using errcode = '22023';
  end if;

  return query
  update public.source_private_details as details
  set
    raw_transcript = case when changes ? 'raw_transcript' then changes ->> 'raw_transcript' else details.raw_transcript end,
    cleaned_transcript = case when changes ? 'cleaned_transcript' then changes ->> 'cleaned_transcript' else details.cleaned_transcript end,
    transcript_quality = case when changes ? 'transcript_quality' then changes ->> 'transcript_quality' else details.transcript_quality end,
    processing_status = case when changes ? 'processing_status' then changes ->> 'processing_status' else details.processing_status end,
    rights_status = case when changes ? 'rights_status' then changes ->> 'rights_status' else details.rights_status end,
    rights_note = case when changes ? 'rights_note' then changes ->> 'rights_note' else details.rights_note end,
    internal_note = case when changes ? 'internal_note' then changes ->> 'internal_note' else details.internal_note end
  where details.source_id = target_source_id
  returning details.source_id, details.lock_version;
end;
$$;

create or replace function public.create_story_relationship(
  target_relationship_type text,
  target_story_id uuid,
  target_related_id uuid,
  attributes jsonb default '{}'::jsonb,
  confirmed boolean default false
)
returns table (
  relationship_type text,
  story_id uuid,
  related_id uuid,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if attributes is null or pg_catalog.jsonb_typeof(attributes) <> 'object' then
    raise exception 'Relationship attributes must be a JSON object'
      using errcode = '22023';
  end if;

  if not private.can_manage_story_relationship(target_story_id) then
    raise exception 'Story relationship update is not permitted'
      using errcode = '42501';
  end if;

  if exists (
    select 1 from public.stories as s
    where s.id = target_story_id
      and s.status = 'published'
  ) and (
    not private.is_active_publisher()
    or confirmed is not true
  ) then
    raise exception 'Confirmed Publisher session required for published Story relationships'
      using errcode = '42501';
  end if;

  if target_relationship_type = 'story_places' then
    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('is_primary', 'relationship_type', 'display_order')
    ) then
      raise exception 'Place relationship contains unsupported fields'
        using errcode = '22023';
    end if;

    if not exists (
      select 1 from public.places as p
      where p.id = target_related_id and p.deleted_at is null
    ) then
      raise exception 'Related Place is unavailable' using errcode = '23503';
    end if;

    return query
    insert into public.story_places (
      story_id,
      place_id,
      is_primary,
      relationship_type,
      display_order
    )
    values (
      target_story_id,
      target_related_id,
      coalesce((attributes ->> 'is_primary')::boolean, false),
      coalesce(attributes ->> 'relationship_type', 'featured'),
      coalesce((attributes ->> 'display_order')::integer, 0)
    )
    returning
      'story_places'::text,
      story_places.story_id,
      story_places.place_id,
      story_places.lock_version;
  elsif target_relationship_type = 'story_themes' then
    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('relevance', 'display_order')
    ) then
      raise exception 'Theme relationship contains unsupported fields'
        using errcode = '22023';
    end if;

    if not exists (
      select 1 from public.themes as t
      where t.id = target_related_id and t.deleted_at is null
    ) then
      raise exception 'Related Theme is unavailable' using errcode = '23503';
    end if;

    return query
    insert into public.story_themes (
      story_id,
      theme_id,
      relevance,
      display_order
    )
    values (
      target_story_id,
      target_related_id,
      coalesce(attributes ->> 'relevance', 'related'),
      coalesce((attributes ->> 'display_order')::integer, 0)
    )
    returning
      'story_themes'::text,
      story_themes.story_id,
      story_themes.theme_id,
      story_themes.lock_version;
  elsif target_relationship_type = 'story_sources' then
    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('is_primary', 'source_role', 'display_order')
    ) then
      raise exception 'Source relationship contains unsupported fields'
        using errcode = '22023';
    end if;

    if not exists (
      select 1 from public.sources as s
      where s.id = target_related_id and s.deleted_at is null
    ) then
      raise exception 'Related Source is unavailable' using errcode = '23503';
    end if;

    return query
    insert into public.story_sources (
      story_id,
      source_id,
      is_primary,
      source_role,
      display_order
    )
    values (
      target_story_id,
      target_related_id,
      coalesce(
        (attributes ->> 'is_primary')::boolean,
        attributes ->> 'source_role' = 'primary',
        false
      ),
      coalesce(attributes ->> 'source_role', 'supporting'),
      coalesce((attributes ->> 'display_order')::integer, 0)
    )
    returning
      'story_sources'::text,
      story_sources.story_id,
      story_sources.source_id,
      story_sources.lock_version;
  else
    raise exception 'Unsupported Story relationship type' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.update_story_relationship(
  target_relationship_type text,
  target_story_id uuid,
  target_related_id uuid,
  expected_lock_version integer,
  attributes jsonb,
  confirmed boolean default false
)
returns table (
  relationship_type text,
  story_id uuid,
  related_id uuid,
  lock_version integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_lock_version integer;
begin
  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if attributes is null
    or pg_catalog.jsonb_typeof(attributes) <> 'object'
    or attributes = '{}'::jsonb then
    raise exception 'Relationship attributes must be a non-empty JSON object'
      using errcode = '22023';
  end if;

  if not private.can_manage_story_relationship(target_story_id) then
    raise exception 'Story relationship update is not permitted'
      using errcode = '42501';
  end if;

  if exists (
    select 1 from public.stories as s
    where s.id = target_story_id
      and s.status = 'published'
  ) and (
    not private.is_active_publisher()
    or confirmed is not true
  ) then
    raise exception 'Confirmed Publisher session required for published Story relationships'
      using errcode = '42501';
  end if;

  if target_relationship_type = 'story_places' then
    select sp.lock_version into current_lock_version
    from public.story_places as sp
    where sp.story_id = target_story_id and sp.place_id = target_related_id
    for update;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('is_primary', 'relationship_type', 'display_order')
    ) then
      raise exception 'Place relationship contains unsupported fields'
        using errcode = '22023';
    end if;
  elsif target_relationship_type = 'story_themes' then
    select st.lock_version into current_lock_version
    from public.story_themes as st
    where st.story_id = target_story_id and st.theme_id = target_related_id
    for update;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('relevance', 'display_order')
    ) then
      raise exception 'Theme relationship contains unsupported fields'
        using errcode = '22023';
    end if;
  elsif target_relationship_type = 'story_sources' then
    select ss.lock_version into current_lock_version
    from public.story_sources as ss
    where ss.story_id = target_story_id and ss.source_id = target_related_id
    for update;

    if exists (
      select 1
      from pg_catalog.jsonb_object_keys(attributes) as key_name
      where key_name not in ('is_primary', 'source_role', 'display_order')
    ) then
      raise exception 'Source relationship contains unsupported fields'
        using errcode = '22023';
    end if;
  else
    raise exception 'Unsupported Story relationship type' using errcode = '22023';
  end if;

  if current_lock_version is null then
    raise exception 'Story relationship not found' using errcode = 'P0002';
  end if;

  if current_lock_version <> expected_lock_version then
    raise exception 'Story relationship was changed by another editor'
      using errcode = '40001';
  end if;

  if target_relationship_type = 'story_places' then
    return query
    update public.story_places as sp
    set
      is_primary = case when attributes ? 'is_primary' then (attributes ->> 'is_primary')::boolean else sp.is_primary end,
      relationship_type = case when attributes ? 'relationship_type' then attributes ->> 'relationship_type' else sp.relationship_type end,
      display_order = case when attributes ? 'display_order' then (attributes ->> 'display_order')::integer else sp.display_order end
    where sp.story_id = target_story_id and sp.place_id = target_related_id
    returning 'story_places'::text, sp.story_id, sp.place_id, sp.lock_version;
  elsif target_relationship_type = 'story_themes' then
    return query
    update public.story_themes as st
    set
      relevance = case when attributes ? 'relevance' then attributes ->> 'relevance' else st.relevance end,
      display_order = case when attributes ? 'display_order' then (attributes ->> 'display_order')::integer else st.display_order end
    where st.story_id = target_story_id and st.theme_id = target_related_id
    returning 'story_themes'::text, st.story_id, st.theme_id, st.lock_version;
  else
    return query
    update public.story_sources as ss
    set
      is_primary = case when attributes ? 'is_primary' then (attributes ->> 'is_primary')::boolean else ss.is_primary end,
      source_role = case when attributes ? 'source_role' then attributes ->> 'source_role' else ss.source_role end,
      display_order = case when attributes ? 'display_order' then (attributes ->> 'display_order')::integer else ss.display_order end
    where ss.story_id = target_story_id and ss.source_id = target_related_id
    returning 'story_sources'::text, ss.story_id, ss.source_id, ss.lock_version;
  end if;
end;
$$;

create or replace function public.delete_story_relationship(
  target_relationship_type text,
  target_story_id uuid,
  target_related_id uuid,
  expected_lock_version integer,
  confirmed boolean default false
)
returns table (
  relationship_type text,
  story_id uuid,
  related_id uuid
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_lock_version integer;
begin
  if expected_lock_version is null then
    raise exception 'Expected lock version is required' using errcode = '22023';
  end if;

  if not private.can_manage_story_relationship(target_story_id) then
    raise exception 'Story relationship deletion is not permitted'
      using errcode = '42501';
  end if;

  if exists (
    select 1 from public.stories as s
    where s.id = target_story_id
      and s.status = 'published'
  ) and (
    not private.is_active_publisher()
    or confirmed is not true
  ) then
    raise exception 'Confirmed Publisher session required for published Story relationships'
      using errcode = '42501';
  end if;

  if target_relationship_type = 'story_places' then
    select sp.lock_version into current_lock_version
    from public.story_places as sp
    where sp.story_id = target_story_id and sp.place_id = target_related_id
    for update;
  elsif target_relationship_type = 'story_themes' then
    select st.lock_version into current_lock_version
    from public.story_themes as st
    where st.story_id = target_story_id and st.theme_id = target_related_id
    for update;
  elsif target_relationship_type = 'story_sources' then
    select ss.lock_version into current_lock_version
    from public.story_sources as ss
    where ss.story_id = target_story_id and ss.source_id = target_related_id
    for update;
  else
    raise exception 'Unsupported Story relationship type' using errcode = '22023';
  end if;

  if current_lock_version is null then
    raise exception 'Story relationship not found' using errcode = 'P0002';
  end if;

  if current_lock_version <> expected_lock_version then
    raise exception 'Story relationship was changed by another editor'
      using errcode = '40001';
  end if;

  if target_relationship_type = 'story_places' then
    return query
    delete from public.story_places as sp
    where sp.story_id = target_story_id and sp.place_id = target_related_id
    returning 'story_places'::text, sp.story_id, sp.place_id;
  elsif target_relationship_type = 'story_themes' then
    return query
    delete from public.story_themes as st
    where st.story_id = target_story_id and st.theme_id = target_related_id
    returning 'story_themes'::text, st.story_id, st.theme_id;
  else
    return query
    delete from public.story_sources as ss
    where ss.story_id = target_story_id and ss.source_id = target_related_id
    returning 'story_sources'::text, ss.story_id, ss.source_id;
  end if;
end;
$$;

create or replace function public.update_atlas_story(
  target_story_id uuid,
  expected_lock_version integer,
  changes jsonb,
  confirmed boolean default false
)
returns table (entity_type text, entity_id uuid, lock_version integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_story public.stories%rowtype;
begin
  select s.* into current_story
  from public.stories as s
  where s.id = target_story_id
  for update;

  if not found then
    raise exception 'Story not found' using errcode = 'P0002';
  end if;
  if not private.can_update_story(target_story_id) then
    raise exception 'Story update is not permitted' using errcode = '42501';
  end if;
  if current_story.status = 'published'
    and (not private.is_active_publisher() or confirmed is not true) then
    raise exception 'Confirmed Publisher session required for published Story edits'
      using errcode = '42501';
  end if;
  if current_story.lock_version <> expected_lock_version then
    raise exception 'Story was changed by another editor' using errcode = '40001';
  end if;
  if changes is null or pg_catalog.jsonb_typeof(changes) <> 'object' then
    raise exception 'Changes must be a JSON object' using errcode = '22023';
  end if;
  if exists (
    select 1 from pg_catalog.jsonb_object_keys(changes) as key_name
    where key_name not in (
      'title', 'subtitle', 'slug', 'summary', 'body', 'atlas_insight',
      'original_language', 'seo_title', 'seo_description', 'cover_image_url',
      'title_zh', 'summary_zh', 'body_zh', 'seo_title_zh',
      'seo_description_zh', 'tags'
    )
  ) then
    raise exception 'Story changes contain protected or unsupported fields'
      using errcode = '22023';
  end if;

  return query
  update public.stories as s set
    title = case when changes ? 'title' then changes ->> 'title' else s.title end,
    subtitle = case when changes ? 'subtitle' then changes ->> 'subtitle' else s.subtitle end,
    slug = case when changes ? 'slug' then changes ->> 'slug' else s.slug end,
    summary = case when changes ? 'summary' then changes ->> 'summary' else s.summary end,
    body = case when changes ? 'body' then changes ->> 'body' else s.body end,
    atlas_insight = case when changes ? 'atlas_insight' then changes ->> 'atlas_insight' else s.atlas_insight end,
    original_language = case when changes ? 'original_language' then changes ->> 'original_language' else s.original_language end,
    seo_title = case when changes ? 'seo_title' then changes ->> 'seo_title' else s.seo_title end,
    seo_description = case when changes ? 'seo_description' then changes ->> 'seo_description' else s.seo_description end,
    cover_image_url = case when changes ? 'cover_image_url' then changes ->> 'cover_image_url' else s.cover_image_url end,
    title_zh = case when changes ? 'title_zh' then changes ->> 'title_zh' else s.title_zh end,
    summary_zh = case when changes ? 'summary_zh' then changes ->> 'summary_zh' else s.summary_zh end,
    body_zh = case when changes ? 'body_zh' then changes ->> 'body_zh' else s.body_zh end,
    seo_title_zh = case when changes ? 'seo_title_zh' then changes ->> 'seo_title_zh' else s.seo_title_zh end,
    seo_description_zh = case when changes ? 'seo_description_zh' then changes ->> 'seo_description_zh' else s.seo_description_zh end,
    tags = case when changes ? 'tags'
      then coalesce(array(select jsonb_array_elements_text(changes -> 'tags')), '{}')
      else s.tags end
  where s.id = target_story_id
  returning 'stories'::text, s.id, s.lock_version;
end;
$$;

revoke all on function private.is_active_publisher() from public, anon, authenticated;

drop function private.publisher_has_aal2();

commit;

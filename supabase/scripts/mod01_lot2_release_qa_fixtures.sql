-- MOD-01 RELEASE QA — comptes fictifs (55432 uniquement, transaction rollback possible).
\set ON_ERROR_STOP on
BEGIN;

-- Modérateur QA
INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
VALUES (
  'a1111111-1111-4111-8111-111111111101',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'mod01-moderator-qa@youmbia.test',
  crypt('Mod01QaModerator!', gen_salt('bf')),
  now(),
  '{"provider":"email","providers":["email"]}',
  '{}',
  now(),
  now()
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.admin_users (email) VALUES ('mod01-moderator-qa@youmbia.test')
ON CONFLICT DO NOTHING;

INSERT INTO public.listing_moderators (email, note, can_manage_moderators)
VALUES ('mod01-moderator-qa@youmbia.test', 'release qa', false)
ON CONFLICT (email) DO UPDATE SET note = EXCLUDED.note;

-- Marketing admin non habilité
INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
VALUES (
  'a1111111-1111-4111-8111-111111111102',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'mod01-marketing-qa@youmbia.test',
  crypt('Mod01QaMarketing!', gen_salt('bf')),
  now(),
  '{"provider":"email","providers":["email"]}',
  '{}',
  now(),
  now()
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.admin_users (email) VALUES ('mod01-marketing-qa@youmbia.test')
ON CONFLICT DO NOTHING;

COMMIT;
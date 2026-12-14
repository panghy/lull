-- Backfill baby.dream_feed = 'open' for existing null babies that already use a dream feed
-- (either via a 'dream_feed' profile fact or a dream_feed row in their current saved plan).
UPDATE "baby" AS b
SET "dream_feed" = 'open'
WHERE b."dream_feed" IS NULL
  AND (
    EXISTS (
      SELECT 1
      FROM "profile_fact" AS pf
      WHERE pf."baby_id" = b."id"
        AND pf."key" = 'dream_feed'
    )
    OR EXISTS (
      SELECT 1
      FROM (
        SELECT "rows"
        FROM "plan" AS p
        WHERE p."baby_id" = b."id"
        ORDER BY p."seq" DESC
        LIMIT 1
      ) AS latest_plan
      WHERE jsonb_typeof(latest_plan."rows") = 'array'
        AND EXISTS (
          SELECT 1
          FROM jsonb_array_elements(latest_plan."rows") AS elem
          WHERE elem->>'kind' = 'dream_feed'
        )
    )
  );

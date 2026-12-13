ALTER TABLE "member" ALTER COLUMN "role" SET DEFAULT 'owner';--> statement-breakpoint
UPDATE "member" AS m
SET "role" = 'owner'
FROM (
  SELECT DISTINCT ON ("family_id") "id"
  FROM "member"
  ORDER BY "family_id", "created_at" ASC, "id" ASC
) AS oldest
WHERE m."id" = oldest."id"
  AND NOT EXISTS (
    SELECT 1
    FROM "member" AS existing_owner
    WHERE existing_owner."family_id" = m."family_id"
      AND existing_owner."role" = 'owner'
  );

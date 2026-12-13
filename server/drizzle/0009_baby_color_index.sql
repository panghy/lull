ALTER TABLE "baby" ADD COLUMN "color_index" integer DEFAULT 0 NOT NULL;--> statement-breakpoint
UPDATE "baby" AS b
SET "color_index" = ranked.idx
FROM (
  SELECT
    "id",
    ((ROW_NUMBER() OVER (PARTITION BY "family_id" ORDER BY "created_at" ASC, "id" ASC) - 1) % 8)::integer AS idx
  FROM "baby"
) AS ranked
WHERE b."id" = ranked."id";--> statement-breakpoint
CREATE UNIQUE INDEX "baby_family_color_index_key" ON "baby" USING btree ("family_id","color_index");--> statement-breakpoint
ALTER TABLE "baby" ADD CONSTRAINT "baby_color_index_check" CHECK ("baby"."color_index" >= 0 AND "baby"."color_index" <= 7);
ALTER TABLE "baby" ADD COLUMN "dream_feed" text;--> statement-breakpoint
ALTER TABLE "baby" ADD CONSTRAINT "baby_dream_feed_check" CHECK ("baby"."dream_feed" IN ('open', 'off'));
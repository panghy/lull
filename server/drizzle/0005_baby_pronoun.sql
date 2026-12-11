ALTER TABLE "baby" ADD COLUMN "pronoun" text;--> statement-breakpoint
ALTER TABLE "baby" ADD CONSTRAINT "baby_pronoun_check" CHECK ("baby"."pronoun" IN ('he', 'she', 'they'));
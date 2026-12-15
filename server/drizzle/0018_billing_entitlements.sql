CREATE TABLE "apple_notification_log" (
	"notification_uuid" text PRIMARY KEY NOT NULL,
	"notification_type" text NOT NULL,
	"subtype" text,
	"original_transaction_id" text,
	"environment" text NOT NULL,
	"received_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "entitlement_override" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"family_id" uuid,
	"apple_sub" text,
	"tier" text NOT NULL,
	"reason" text NOT NULL,
	"expires_at" timestamp with time zone,
	"note" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "family_subscription" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"original_transaction_id" text NOT NULL,
	"family_id" uuid,
	"subscriber_member_id" uuid,
	"subscriber_apple_sub" text,
	"app_account_token" uuid,
	"product_id" text NOT NULL,
	"tier" text NOT NULL,
	"status" text NOT NULL,
	"environment" text NOT NULL,
	"current_period_end" timestamp with time zone,
	"auto_renew_product_id" text,
	"grace_expires_at" timestamp with time zone,
	"last_tx_signed_at" timestamp with time zone,
	"last_renewal_signed_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
ALTER TABLE "family" ADD COLUMN "transition_grace_until" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "llm_call" ADD COLUMN "billing_mode" text DEFAULT 'byok' NOT NULL;--> statement-breakpoint
ALTER TABLE "entitlement_override" ADD CONSTRAINT "entitlement_override_family_id_family_id_fk" FOREIGN KEY ("family_id") REFERENCES "public"."family"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "family_subscription" ADD CONSTRAINT "family_subscription_family_id_family_id_fk" FOREIGN KEY ("family_id") REFERENCES "public"."family"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "family_subscription" ADD CONSTRAINT "family_subscription_subscriber_member_id_member_id_fk" FOREIGN KEY ("subscriber_member_id") REFERENCES "public"."member"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "apple_notification_log_original_tx_idx" ON "apple_notification_log" USING btree ("original_transaction_id");--> statement-breakpoint
CREATE INDEX "entitlement_override_family_idx" ON "entitlement_override" USING btree ("family_id");--> statement-breakpoint
CREATE INDEX "entitlement_override_apple_sub_idx" ON "entitlement_override" USING btree ("apple_sub");--> statement-breakpoint
CREATE UNIQUE INDEX "family_subscription_original_tx_key" ON "family_subscription" USING btree ("original_transaction_id");--> statement-breakpoint
CREATE INDEX "family_subscription_family_idx" ON "family_subscription" USING btree ("family_id");--> statement-breakpoint
CREATE INDEX "family_subscription_apple_sub_idx" ON "family_subscription" USING btree ("subscriber_apple_sub");--> statement-breakpoint
CREATE INDEX "family_subscription_app_account_token_idx" ON "family_subscription" USING btree ("app_account_token");
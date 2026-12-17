ALTER TABLE "device" ADD COLUMN "parent_device_id" uuid;--> statement-breakpoint
ALTER TABLE "device" ADD CONSTRAINT "device_parent_device_id_device_id_fk" FOREIGN KEY ("parent_device_id") REFERENCES "public"."device"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "device_parent_idx" ON "device" USING btree ("parent_device_id");
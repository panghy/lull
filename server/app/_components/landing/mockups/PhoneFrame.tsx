import type { CSSProperties, ReactNode } from "react";

interface PhoneFrameProps {
  label: string;
  className?: string;
  style?: CSSProperties;
  children: ReactNode;
}

export function PhoneFrame({ label, className, style, children }: PhoneFrameProps) {
  const classes = className ? `lull-phone ${className}` : "lull-phone";
  return (
    <div className={classes} style={style} role="img" aria-label={label}>
      <div className="lull-phone-viewport" aria-hidden="true">
        <div className="lull-phone-inner">{children}</div>
      </div>
    </div>
  );
}

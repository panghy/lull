import type { CSSProperties } from "react";

interface PhoneFrameProps {
  src: string;
  alt: string;
  className?: string;
  style?: CSSProperties;
  priority?: boolean;
  loading?: "eager" | "lazy";
}

export function PhoneFrame({
  src,
  alt,
  className,
  style,
  priority = false,
  loading,
}: PhoneFrameProps) {
  const classes = className ? `lull-phone ${className}` : "lull-phone";
  return (
    <div className={classes} style={style}>
      <img
        src={src}
        alt={alt}
        width={780}
        height={1695}
        className="lull-phone-screen"
        loading={priority ? "eager" : (loading ?? "lazy")}
        decoding={priority ? "sync" : "async"}
        {...(priority ? { fetchPriority: "high" } : {})}
      />
    </div>
  );
}

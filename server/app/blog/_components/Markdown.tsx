import type { CSSProperties, ReactNode } from "react";

import { type Block, type Inline, isExternalHref } from "@/lib/blog/markdown";

import { accentLinkStyle, sectionTitleStyle } from "../../_components/SiteShell";

const subTitleStyle: CSSProperties = {
  ...sectionTitleStyle,
  fontSize: 18,
  margin: "24px 0 8px",
};

const tableWrapStyle: CSSProperties = {
  overflowX: "auto",
  margin: "16px 0",
  border: "1px solid #ffffff0f",
  borderRadius: 16,
  background: "#11111f",
};

const tableStyle: CSSProperties = {
  width: "100%",
  borderCollapse: "collapse",
  fontSize: 14,
  lineHeight: 1.45,
  minWidth: 560,
};

const cellStyle: CSSProperties = {
  padding: "10px 12px",
  textAlign: "left",
  verticalAlign: "top",
  borderBottom: "1px solid #ffffff0f",
};

function renderInline(nodes: Inline[], keyPrefix = ""): ReactNode[] {
  return nodes.map((node, index) => {
    const key = `${keyPrefix}${index}`;
    if (node.type === "text") return node.text;
    if (node.type === "strong") {
      return (
        <strong key={key} style={{ color: "#d6d0e4" }}>
          {renderInline(node.children, `${key}-`)}
        </strong>
      );
    }
    const external = isExternalHref(node.href);
    return (
      <a
        key={key}
        href={node.href}
        style={accentLinkStyle}
        {...(external ? { target: "_blank", rel: "nofollow noopener" } : {})}
      >
        {renderInline(node.children, `${key}-`)}
      </a>
    );
  });
}

export function Markdown({ blocks }: { blocks: Block[] }) {
  return (
    <>
      {blocks.map((block, index) => {
        switch (block.type) {
          case "heading":
            return block.level === 2 ? (
              <h2 key={index} style={sectionTitleStyle}>
                {renderInline(block.children)}
              </h2>
            ) : (
              <h3 key={index} style={subTitleStyle}>
                {renderInline(block.children)}
              </h3>
            );
          case "paragraph":
            return (
              <p key={index} style={{ lineHeight: 1.65 }}>
                {renderInline(block.children)}
              </p>
            );
          case "list": {
            const ListTag = block.ordered ? "ol" : "ul";
            return (
              <ListTag
                key={index}
                style={{ paddingLeft: 22, display: "flex", flexDirection: "column", gap: 8, lineHeight: 1.6 }}
              >
                {block.items.map((item, itemIndex) => (
                  <li key={itemIndex}>{renderInline(item)}</li>
                ))}
              </ListTag>
            );
          }
          case "table":
            return (
              <div key={index} style={tableWrapStyle}>
                <table style={tableStyle}>
                  <thead>
                    <tr>
                      {block.header.map((cell, cellIndex) => (
                        <th key={cellIndex} scope="col" style={{ ...cellStyle, color: "#d6d0e4", fontWeight: 600 }}>
                          {renderInline(cell)}
                        </th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {block.rows.map((row, rowIndex) => (
                      <tr key={rowIndex}>
                        {row.map((cell, cellIndex) => (
                          <td key={cellIndex} style={cellStyle}>
                            {renderInline(cell)}
                          </td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            );
        }
      })}
    </>
  );
}

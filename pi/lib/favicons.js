import { randomInt } from "node:crypto";
import { readFileSync } from "node:fs";
import { iconBytes, iconPath } from "./favicon-cache.js";

export function cachedIcons(output) {
  const icons = new Map();
  let id = randomInt(0x10000, 0xf00000);
  return (domain) => {
    if (icons.has(domain)) return icons.get(domain);
    const path = iconPath(domain);
    if (!path) return "";
    let pixels;
    try {
      pixels = readFileSync(path);
    } catch (error) {
      if (error.code === "ENOENT") return "";
      throw error;
    }
    if (pixels.length !== iconBytes) return "";
    id++;
    const data = pixels.toString("base64");
    output.write(`\x1b_Ga=T,U=1,f=32,s=32,v=32,c=2,r=1,i=${id},q=2,m=1;${data.slice(0, 4096)}\x1b\\`);
    output.write(`\x1b_Gm=0,q=2;${data.slice(4096)}\x1b\\`);
    // Kitty virtual placements encode the image ID in the foreground and row/column in combining marks.
    const icon = `\x1b[38;2;${id >> 16};${(id >> 8) & 255};${id & 255}m\u{10eeee}\u0305\u0305\u{10eeee}\u0305\u030d\x1b[39m`;
    icons.set(domain, icon);
    return icon;
  };
}

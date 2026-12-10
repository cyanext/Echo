// 文件药丸的彩色文件图标：复用自 Lane web/fileicons.js（伙伴云 NAS 彩色图标体系）。
// 圆角文档 + 折角，按扩展名上色；文件夹为黄色。返回 data:image/svg+xml 地址，纯函数无副作用。
(function (root) {
  "use strict";

  const KC = {
    doc: "#2f6bff",
    xls: "#1f9d5c",
    ppt: "#f26b1d",
    pdf: "#e5484d",
    html: "#5b5bd6",
    md: "#0ea5e9",
    img: "#0ea5a0",
    video: "#8b5cf6",
    zip: "#d99a1e",
    file: "#8f959e",
  };
  const SW = 'stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" fill="none"';
  const GLYPH = {
    doc: `<path ${SW} d="M13 21h14M13 25.5h14M13 30h9"/>`,
    xls: `<rect ${SW} x="12.5" y="19.5" width="15" height="12" rx="1.6"/><path ${SW} d="M12.5 25.5h15M20 19.5v12"/>`,
    ppt: `<circle ${SW} cx="20" cy="25.5" r="5.6"/><path fill="#fff" d="M20 25.5V19.9a5.6 5.6 0 0 1 5.6 5.6z"/>`,
    pdf: '<text x="20" y="29.2" fill="#fff" font-family="-apple-system,Helvetica,Arial" font-size="8.6" font-weight="700" text-anchor="middle">PDF</text>',
    html: `<path ${SW} d="M15.5 21.5 12 25.5l3.5 4M24.5 21.5l3.5 4-3.5 4M21.6 20l-3.2 11"/>`,
    md: `<path ${SW} d="M12 30.5v-9l3.5 4 3.5-4v9M25 21.5v8M22.2 27l2.8 3 2.8-3"/>`,
    img: '<path fill="#fff" d="M11.5 31.5 16.5 25l3.6 4 2.4-2.6 5 5.1z"/><circle fill="#fff" cx="24.8" cy="21.2" r="2"/>',
    video: '<path fill="#fff" d="M17 20v11l9.2-5.5z"/>',
    zip: `<path stroke="#fff" stroke-width="2.4" stroke-dasharray="2 2" d="M20 4.5v13"/><rect ${SW} x="16" y="20" width="8" height="10.5" rx="2"/><path ${SW} d="M16 24.5h8"/>`,
    file: `<path ${SW} d="M14 23h12M14 28h8"/>`,
  };
  const uri = (svg) => "data:image/svg+xml;charset=utf-8," + encodeURIComponent(svg);

  const FOLDER = uri(
    '<svg viewBox="3 3.45 34 34" xmlns="http://www.w3.org/2000/svg">'
    + '<path fill="#e9a325" d="M4 10.5A3.5 3.5 0 0 1 7.5 7h8.4a3 3 0 0 1 2.2 1l2.4 2.6h12a3.5 3.5 0 0 1 3.5 3.5v15.4a3.5 3.5 0 0 1-3.5 3.5h-25A3.5 3.5 0 0 1 4 29.5z"/>'
    + '<path fill="#fcc94a" d="M4 15.5A3.5 3.5 0 0 1 7.5 12h25a3.5 3.5 0 0 1 3.5 3.5v15a3.5 3.5 0 0 1-3.5 3.5h-25A3.5 3.5 0 0 1 4 30.5z"/>'
    + '<path fill="#fff" opacity=".35" d="M7.5 12h25a3.5 3.5 0 0 1 3.5 3.5V16H4v-.5A3.5 3.5 0 0 1 7.5 12z"/></svg>'
  );

  const KIND = {};
  for (const [exts, k] of [
    ["html htm", "html"],
    ["md markdown mdown mkdn", "md"],
    ["docx doc", "doc"],
    ["xlsx csv xlsm xls", "xls"],
    ["pptx ppt", "ppt"],
    ["pdf", "pdf"],
    ["png jpg jpeg gif webp svg heic bmp tif tiff", "img"],
    ["mp4 m4v mov webm", "video"],
    ["zip rar 7z tar gz", "zip"],
  ]) {
    for (const e of exts.split(" ")) KIND[e] = k;
  }

  const cache = {};
  function kindIcon(k) {
    if (!cache[k]) {
      cache[k] = uri(
        '<svg viewBox="3.25 3 34 34" xmlns="http://www.w3.org/2000/svg">'
        + `<path fill="${KC[k]}" d="M10.5 3h13.3l10.2 10.2V33a4 4 0 0 1-4 4H10.5a4 4 0 0 1-4-4V7a4 4 0 0 1 4-4z"/>`
        + `<path fill="#fff" opacity=".38" d="M23.8 3v6.2a4 4 0 0 0 4 4H34z"/>${GLYPH[k]}</svg>`
      );
    }
    return cache[k];
  }

  function fileIcon(name, dir) {
    const ext = (/\.([^./]+)$/.exec(String(name == null ? "" : name).replace(/^\.+/, "")) || [])[1];
    const low = ext ? ext.toLowerCase() : "";
    return dir || !low ? FOLDER : kindIcon(KIND[low] || "file");
  }

  const api = { fileIcon, kindIcon, FOLDER };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  root.EchoFileIcons = api;
})(typeof globalThis !== "undefined" ? globalThis : window);

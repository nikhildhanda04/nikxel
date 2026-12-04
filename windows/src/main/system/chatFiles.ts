import * as fs from "fs";
import * as path from "path";
import { shell } from "electron";
import { documentsRoot } from "../core/paths";
import { NoteExporter, renderPDF } from "../recording/noteExporter";

/// Documents the chat writes when asked ("make a SOW from this meeting", "draft a proposal"). The reply carries
/// the document between file markers; Nikxel saves it under Documents/nikxel/files and the chat shows it as a
/// card that opens it as a PDF or Word file. Nikxel writes the file, not the agent, so the chat's read-only
/// command list still holds. Mirrors src/ChatFiles.swift.
export const filesDir = (): string => path.join(documentsRoot(), "nikxel", "files");

/// Asking for something to keep and send: worth Sonnet, more time, and a file.
export function wantsDocument(text: string): boolean {
  const t = text.toLowerCase();
  return /\b(make|write|draft|create|prepare|generate|build|turn|convert|export|give me|put together|redo|rewrite)\b/.test(t)
    && /\b(sow|statement of work|scope of work|proposal|document|doc|docx|pdf|word file|word doc|letter|contract|agreement|report|brief|quotation|quote|invoice|spec|specification|sop|policy|memo|one-pager)\b/.test(t);
}

/// A document request, or a follow-up on the document the last answer made ("make it look like this file").
export function isDocumentTurn(text: string, lastAnswer?: string): boolean {
  return wantsDocument(text) || !!lastAnswer?.includes("\n(Saved as ");   // chatLog.docsNote's line
}

/// Added to a document request. The markers are what `extract` takes the file from.
export const instructions =
  "(This is a document request. Write the document in full, the way a careful professional would: complete, " +
  "specific, well structured, using every relevant detail from the notes, attachments and conversation. Use " +
  "[brackets] only for facts they don't give. Put the whole document between a line \"<<<FILE: <short file name>>>>\" " +
  "and a line \"<<<END>>>\": in Markdown starting with a \"# \" title; or, when they want a particular look (brand " +
  "colours, a logo block, cards, \"like this file\"), as one complete HTML page with all its CSS inline, its file " +
  "name ending \".html\", sized for US Letter print (that one comes as a PDF only: when they want Word, use Markdown). Open any file they point to and match its colours, fonts and " +
  "layout. Outside the markers, say in one or two lines what you made and what to fill in. To revise a document " +
  "from earlier, read its saved file and write the whole new version the same way, with the same file name. " +
  "Nikxel saves the file and makes the PDF and Word copies itself: never say the chat is read-only, never offer " +
  "to install tools, and never say you can't make, restyle or rebuild a file.)";

/// The reply with each document taken out and saved; a revision under the same name replaces it.
export function extract(reply: string, dir = filesDir()): { text: string; files: string[] } {
  const files: string[] = [];
  let text = reply.replace(/<<<FILE:\s*(.+?)>>>[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]*<<<END>>>/g, (whole, name: string, body: string) => {
    const file = path.join(dir, fileName(name) + (/\.html?\s*$/i.test(name) ? ".html" : ".md"));
    try {
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(file, body.trim() + "\n", "utf8");
    } catch { return whole; }
    files.push(file);
    return "";
  });
  text = text.trim();
  return { text: !text && files.length ? "Here it is." : text, files };
}

/// "SOW – Produce POS.pdf" -> "SOW – Produce POS": no path characters, no extension, never empty.
export function fileName(raw: string): string {
  const s = raw.trim().replace(/\.(md|markdown|html?|pdf|docx?|txt)$/i, "").replace(/[/\\:*?"<>|\n\r\t]/g, " ")
    .replace(/^[. ]+/, "").slice(0, 80).trim();
  return s || "Document";
}

/// Makes the PDF or Word copy beside the saved document and opens it; "show" reveals the file instead.
/// Only files in the documents folder. null when done, else what to tell them.
export async function open(file: string, as: string, dir = filesDir()): Promise<string | null> {
  const p = path.resolve(file), html = path.extname(p) === ".html";
  let text: string;
  try {
    if (path.dirname(p).toLowerCase() !== path.resolve(dir).toLowerCase() || !(html || path.extname(p) === ".md")) throw new Error();
    text = fs.readFileSync(p, "utf8");
  } catch { return "That file isn't there any more."; }
  if (as === "show") { shell.showItemInFolder(p); return null; }
  const word = as === "word";
  // Word flattens a styled page's tables and layout, so those are PDF only.
  if (word && html) return "This one has its own look, so it comes as a PDF. Ask for a plain version if you need Word.";
  try {
    let out: string;
    if (!html) out = await NoteExporter.export(text, p, word ? "word" : "pdf");
    else {
      // A page with its own look: printed as it draws, backgrounds and all.
      out = p.replace(/\.html$/, ".pdf");
      await fs.promises.writeFile(out, await renderPDF(text, true));
    }
    const err = await shell.openPath(out);
    return err ? `Couldn't open it: ${err}` : null;
  } catch { return `Couldn't make the ${word ? "Word file" : "PDF"}.`; }
}

import { statementLines } from "./accounting";

// A constrained camt.053 profile. Never discard unsupported or pending lines.
export function readStatementXml(xml: string, currency: string) {
  function reject(): never {
    throw Error("Choose a camt.053.001.08 statement with dated, booked entries in " + currency + " and unique bank references.");
  }
  if (xml.length > 64000 || /<!DOCTYPE|<!ENTITY/i.test(xml)) reject();
  const root = new DOMParser().parseFromString(xml, "application/xml").documentElement;
  const ns = "urn:iso:std:iso:20022:tech:xsd:camt.053.001.08";
  if (root.localName !== "Document" || root.namespaceURI !== ns) reject();
  function many(el: Element, name: string) {
    const nodes = Array.from(el.children).filter(n => n.localName === name);
    if (nodes.some(n => n.namespaceURI !== ns)) reject();
    return nodes;
  }
  function one(el: Element, name: string) {
    const nodes = many(el, name);
    if (nodes.length !== 1) reject();
    return nodes[0];
  }
  function value(el: Element) {
    if (el.childElementCount) reject();
    return el.textContent?.trim() || "";
  }
  const statements = many(one(root, "BkToCstmrStmt"), "Stmt");
  if (!statements.length) reject();
  const lines: string[] = [];
  for (const statement of statements) {
    const account = one(statement, "Acct");
    const id = one(account, "Id");
    if (id.childElementCount !== 1) reject();
    const number = many(id, "IBAN").length ? value(one(id, "IBAN")) : value(one(one(id, "Othr"), "Id"));
    if (!/^[A-Za-z0-9._-]{1,35}$/.test(number) ||
        (many(account,"Ccy").length && value(one(account,"Ccy")) !== currency)) reject();
    const entries = many(statement, "Ntry");
    if (!entries.length) reject();
    for (const entry of entries) {
      const amount = one(entry,"Amt");
      const direction = value(one(entry,"CdtDbtInd"));
      const booked = value(one(one(entry,"BookgDt"),"Dt"));
      const reference = value(one(entry, many(entry,"AcctSvcrRef").length ? "AcctSvcrRef" : "NtryRef"));
      if (value(one(one(entry,"Sts"),"Cd")) !== "BOOK" ||
          !["DBIT","CRDT"].includes(direction) || amount.getAttribute("Ccy") !== currency ||
          !/^\d+(\.\d{1,3})?$/.test(value(amount)) || !reference || reference === "NOTPROVIDED" ||
          !/^\d{4}-\d{2}-\d{2}$/.test(booked) || /[\r\n,]/.test(reference)) reject();
      // Keep a masked source marker. Collisions require manual review, never merging.
      lines.push([booked, "AC-" + number.slice(-4) + "/" + reference, (direction === "DBIT" ? "-" : "") + value(amount)].join(","));
    }
  }
  if (root.getElementsByTagNameNS("*", "Ntry").length !== lines.length) reject();
  const csv = lines.join("\n");
  if (csv.length > 64000) reject();
  statementLines(csv);
  return csv;
}

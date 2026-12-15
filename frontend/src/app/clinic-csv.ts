import type { Row } from "./clinic-catalog";

export function parseSheet(text:string,bank:boolean):Record<string,string>[] {
 const header=bank?"day,reference,amount":"key,owner,phone,animal,species";
 const lines=text.replace(/^\uFEFF/,"").trim().split(/\r?\n/);
 if(lines.shift()?.trim().toLowerCase()!==header||!lines.length||lines.length>(bank?200:100))
  throw Error("Check the header and row count. Use "+header);
 const fields=header.split(",");
 return lines.map((line,i)=>{
  const cells:string[]=[];
  let cell="",quoted=false;
  for(let j=0;j<line.length;j++){
   const ch=line[j];
   if(ch==='"'){
    if(quoted&&line[j+1]==='"'){cell+='"';j++;}
    else quoted=!quoted;
   }else if(!quoted&&ch===","){cells.push(cell.trim());cell="";}
   else cell+=ch;
  }
  cells.push(cell.trim());
  if(quoted||cells.length!==fields.length||cells.some(x=>!x))throw Error("Invalid CSV row "+(i+2));
  return Object.fromEntries(fields.map((f,n)=>[f,cells[n]]));
 });
}

export function saveSheet(name:string,columns:string[],rows:Row[]){
 const encode=(value:unknown)=>{
  const text=String(value??"");
  const safe=typeof value==="string"&&/^\s*[=+@-]/.test(text)?"'"+text:text;
  return '"'+safe.replaceAll('"','""')+'"';
 };
 const csv=[columns,...rows.map(row=>columns.map(column=>row[column]))]
   .map(values=>values.map(encode).join(",")).join("\r\n");
 const a=document.createElement("a");
 a.download=name+".csv";a.href=URL.createObjectURL(new Blob(["\uFEFF",csv],{type:"text/csv;charset=utf-8"}));
 a.click();setTimeout(()=>URL.revokeObjectURL(a.href),1000);
}

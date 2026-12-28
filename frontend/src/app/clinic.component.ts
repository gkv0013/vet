import { Component, computed, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";
import { actions, adminOnly, Area, areas, fields, labels, Page, Row } from "./clinic-catalog";
import { parseSheet, saveSheet } from "./clinic-csv";
import { CheckoutV2Component } from "./checkout-v2.component";
import { FinanceV2Component } from "./finance-v2.component";
import { ClinicalV2Component } from "./clinical-v2.component";
import { OfficeComponent } from "./office.component";
import { BranchCareComponent } from "./branch-care.component";
import { PurchaseOrdersComponent } from "./purchase-orders.component";
import { SettlementsComponent } from "./settlements.component";

interface Receipt {
 existingInvoices?: string[];
 id?: string; label?: string; signature?: string; total: string; currency: string;
 method?: string; reference?: string; lines: Row[];
}
type Output = Receipt & {code?: string};
const today = new Date().toISOString().slice(0,10);
const empty:Page={items:[],more:false};

@Component({
 selector:"vet-clinic",standalone:true,imports:[FormsModule, CheckoutV2Component,FinanceV2Component,ClinicalV2Component,OfficeComponent,
 BranchCareComponent,PurchaseOrdersComponent,SettlementsComponent],
 templateUrl:"./clinic.component.html",styleUrl:"./clinic.component.css",
})
export class ClinicComponent {
 private readonly api=inject(ApiService);
 readonly session=this.api.session()!;
 readonly preferences=inject(PreferencesService);
 readonly rtl=this.preferences.rtl;
 readonly admin=this.session.user.role==="admin";
 readonly page=signal("core");
 readonly role=this.session.user.role;
 readonly sections=areas.filter(a=>((this.admin&&a.id!=="decisions")||a.roles.split(" ").includes(this.session.user.role)) &&
  (!this.session.user.deskBranch||!["patient","consolidate"].includes(a.id)));
 readonly area=signal(this.sections[0]);
 readonly tabs=computed(()=>this.area().actions.filter(k=>(this.admin||!adminOnly.includes(k))&&(k!=="sign"||this.session.user.role==="vet")));
 readonly actions=actions;
 readonly fields=fields;
 readonly branches=signal<Row[]>([]);
 branch=this.session.user.deskBranch||this.session.tenant.id;
 readonly rows=signal<Page>(empty);
 readonly busy=signal(false);
 readonly error=signal("");
 readonly notice=signal("");
 readonly url=signal("");
 readonly preview=signal<Receipt|null>(null);
 readonly choices=signal<Page>(empty);
 readonly searchField=signal("");
 readonly selection=signal<Row|null>(null);
 readonly columns=computed(()=>{
  const hidden=new Set(["id","sourceId","tariffId","contract","version","lines","prompts"]);
  if(this.area().id==="charges")for(const key of ["origin","source","tariff","visit","provider"])hidden.add(key);
  return [...new Set(this.rows().items.flatMap(row=>Object.keys(row)))].filter(key=>!hidden.has(key));
 });
 mode="";
 values:Record<string,string|number|boolean>={};
 chosen:Record<string,Row>={};
 prompts:string[]=[];
 answers:string[]=[];
 csv:Record<string,string>[]=[];
 patient:Row|null=null;
 query="";
 term="";
 offset=0;
 choiceOffset=0;
 from=today.slice(0,8)+"01";
 to=today;
 group="kind";
 kind="";
 tender="Invoice";
 reference="";
 selected=new Set<string>();
 cart:{lot:string;qty:number;name:string}[]=[];
 private sequence=0;
 private lookupSequence=0;

 constructor(){void this.initialize();}
 t(value:string){const [en,ar]=value.split("|");return this.rtl()&&ar?ar:en;}
 private async initialize(){
  try{
   this.branches.set((await this.fetch("branches")).items);
   this.open(this.sections[0]);
  }catch(e){this.fail(e);}
 }
 private fetch(action:string,q="",offset=0){
  return this.api.post<Page>("/clinic/query",{action,branch:this.branch,q,offset,
   patient:this.patient?.["id"],from:this.from,to:this.to,group:this.group,kind:this.kind});
 }
 private fail(e:unknown){this.error.set(e instanceof Error?e.message:this.t("Unable to load records.|تعذر تحميل السجلات."));}
 open(area:Area){
  this.area.set(area);this.patient=null;this.selection.set(null);this.selected.clear();this.cart=[];
  this.query="";this.kind="";this.url.set("");this.reset(this.tabs()[0]||"");void this.refresh();
 }
 reset(mode:string){
  this.mode=mode;this.url.set("");this.values={};this.chosen={};this.csv=[];this.prompts=[];this.answers=[];this.tender="Invoice";this.reference="";
  this.closeLookup();this.preview.set(null);this.error.set("");this.notice.set("");
 }
 async refresh(offset=0){
  const seq=++this.sequence;
  this.rows.set(empty);this.selection.set(null);this.offset=offset;this.error.set("");
  if(this.preview()?.signature)this.preview.set(null);
  if(this.area().patient&&!this.patient){this.busy.set(false);return;}
  this.busy.set(true);
  try{
   const result=await this.fetch(this.area().id,this.query,offset);
   if(seq===this.sequence)this.rows.set(result);
  }catch(e){if(seq===this.sequence)this.fail(e);}
  finally{if(seq===this.sequence)this.busy.set(false);}
 }
 inputs(){
  return (actions[this.mode]?.[1]||"").split(" ").filter(Boolean).map(raw=>{
   const key=raw.replace("?",""); const [name,type]=fields[key];
   return {key,title:this.t(labels[this.mode+"."+key]||name),type:type||"text",required:!raw.endsWith("?")};
  }).filter(f=>(f.key!=="product"||this.mode!=="map"||["dispense","supply","retail"].includes(String(this.values["category"])))
    &&(f.key!=="test"||this.values["category"]==="lab")&&(f.key!=="authority"||this.values["method"]));
 }
 label(row:Row|undefined|null){
  if(!row)return this.t("Choose…|اختر…");
  return ["name","animal","contact","status","price","date","category","description","doctor"].map(k=>row[k]).filter(Boolean).join(" · ");
 }
 closeLookup(){++this.lookupSequence;this.searchField.set("");this.choices.set(empty);}
 async lookup(key:string,offset=0){
  if(this.busy())return;
  if(this.searchField()!==key)this.term="";
  this.searchField.set(key);this.choiceOffset=offset;this.error.set("");this.choices.set(empty);
  const seq=++this.lookupSequence;
  try{
   const kind=key==="current"?"patient":key==="sale"?"stock":fields[key][1]!.slice(1);
   const data=await this.fetch(kind,this.term,offset);
   if(seq===this.lookupSequence)this.choices.set(data);
  }catch(e){if(seq===this.lookupSequence)this.fail(e);}
 }
 choose(row:Row){
  const key=this.searchField();this.closeLookup();this.preview.set(null);
  if(key==="current"){
   this.patient=row;this.selected.clear();this.cart=[];this.reset(this.mode);this.query="";void this.refresh();return;
  }
  if(key==="sale"){
   const item=this.cart.find(x=>x.lot===row["id"]);
   if(item)item.qty++;else this.cart.push({lot:String(row["id"]),qty:1,name:this.label(row)});
   return;
  }
  this.values[key]=String(row[key==="source"?"source":"id"]);this.chosen[key]=row;
  if(key==="record")this.values["version"]=Number(row["version"]);
  if(key==="form"){this.prompts=row["prompts"] as string[];this.answers=this.prompts.map(()=>"");}
  if(key==="policy")this.values["quantity"]=Number(row["required"]);
 }
 validChoice(row:Row){
  switch(this.searchField()){
   case "sale":return Number(row["sellable"])>0;
   case "source":return this.mode!=="cover"||row["category"]==="encounter";
   case "record":return !row["linked"]&&(this.mode==="comment"||
     (this.mode==="sign"&&["draft","review"].includes(String(row["status"]))&&["result","encounter"].includes(String(row["type"])))||
     (this.mode==="result"&&["processing","acquired"].includes(String(row["status"]))));
   case "lead":return row["status"]==="open";
   case "proposal":return !row["closed"];
   case "policy":return Number(row["required"])>0;
   default:return true;
  }
 }
 toggle(row:Row){
  const key=String(row["source"]);this.preview.set(null);
  if(this.selected.has(key))this.selected.delete(key);else this.selected.add(key);
 }
 async upload(event:Event){
  this.csv=[];this.error.set("");
  const file=(event.target as HTMLInputElement).files?.[0];
  if(!file)return;
  const mode=this.mode;
  try{
   if(file.size>48000)throw Error(this.t("Use a CSV under 48 KB.|استخدم ملفا أصغر من ٤٨ كيلوبايت."));
   const parsed=parseSheet(await file.text(),mode==="feed");
   if(this.mode===mode)this.csv=parsed;
  }catch(e){this.fail(e);}
 }
 async submit(issue=false){
  if(this.busy())return;
  this.error.set("");this.notice.set("");this.url.set("");this.busy.set(true);
  const command:Record<string,unknown>={branch:this.branch,action:issue?"checkout":this.mode};
  try{
   for(const f of this.inputs()){
    const value=this.values[f.key];
    if(f.type==="file"){
     if(!this.csv.length)throw Error(this.t("Select a valid CSV file.|اختر ملف بيانات صالحا."));
     command["lines"]=this.csv;continue;
    }
    if(value==null||value===""||value===false){
     if(f.required)throw Error(f.title+" · "+this.t("Required|مطلوب"));
     continue;
    }
    command[f.key]=f.type==="datetime-local"?new Date(String(value)).toISOString():value;
   }
   if(this.area().patient)command["patient"]=this.patient?.["id"];
   if(this.values["record"])command["version"]=this.values["version"];
   if(this.mode==="note")command["answers"]=this.answers;
   if(this.mode==="preview")Object.assign(command,{sources:[...this.selected],cart:this.cart.map(({lot,qty})=>({lot,qty}))});
   if(issue)Object.assign(command,{method:this.tender,reference:this.reference,signature:this.preview()?.signature});
   if(new Blob([JSON.stringify(command)]).size>64000)throw Error(this.t("Reduce the batch size.|قلل حجم الدفعة."));
   const result=await this.api.post<Output>("/clinic/command",command);
   if(this.mode==="preview"&&!issue){this.preview.set(result);return;}
   this.reset(this.mode);this.cart=[];this.selected.clear();
   if(result.code)this.url.set(location.origin+"/today#clinic="+result.code);
   if(issue)this.preview.set(result);
   this.notice.set(this.t("Saved|تم الحفظ")+" · "+(result.label||result.id));
   await this.refresh();
  }catch(e){this.fail(e);}
  finally{this.busy.set(false);}
 }
 list(value:unknown):Row[]{return Array.isArray(value)?value:[];}
 display(value:unknown){return value==null?"—":Array.isArray(value)?value.join(", "):String(value);}
 title(key:string){return this.preferences.text(key.replace(/([A-Z])/g," $1").replace(/^./,c=>c.toUpperCase()));}
 exportPage(){saveSheet(this.area().id,this.columns(),this.rows().items);}
 print(){window.print();}
}

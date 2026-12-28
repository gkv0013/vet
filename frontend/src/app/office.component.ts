import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";
import { Page, Row } from "./clinic-catalog";
import { saveSheet } from "./clinic-csv";

const now=new Date();
const today = new Date(now.getTime()-now.getTimezoneOffset()*60000).toISOString().slice(0,10);
const tabs = [
 ["run","Reports","التقارير","all"],
 ["reports","Dashboard","لوحة المعلومات","all"],
 ["reviews","Approvals","الموافقات","admin billing inventory"],
 ["rules","Approval rules","قواعد الموافقة","admin"],
 ["leads","Lead pipeline","طلبات العملاء","admin reception vet nurse"],
 ["portal","Owner access","دخول المالك","admin reception vet nurse"],
 ["permission","Contact permissions","أذونات التواصل","admin reception"],
 ["audience","New campaign","حملة جديدة","admin reception"],
 ["campaigns","Campaign status","حالة الحملات","admin reception"],
];
const defaults=()=>({kind:"",status:"",from:today.slice(0,8)+"01",to:today,dimension:"day",metric:"count"});

@Component({
 selector:"vet-office",standalone:true,imports:[FormsModule],
 templateUrl:"./office.component.html",styleUrl:"./clinic.component.css",
})
export class OfficeComponent {
 private readonly api=inject(ApiService);
 readonly prefs=inject(PreferencesService);
 readonly rtl=this.prefs.rtl;
 readonly session=this.api.session()!;
 readonly role=this.session.user.role;
 readonly sections=tabs.filter(t=>t[3]==="all"||t[3].split(" ").includes(this.role));
 readonly busy=signal(false);
 readonly error=signal("");
 readonly feedback=signal("");
 readonly privateLink=signal("");
 readonly rows=signal<Row[]>([]);
 readonly staff=signal<Row[]>([]);
 readonly patients=signal<Row[]>([]);
 readonly visits=signal<Row[]>([]);
 readonly branches=signal<Row[]>([]);
 readonly overview=signal<{report:Row;records:number;groups:number}[]>([]);
 readonly pane=signal("run");
 branch=this.session.user.deskBranch||this.session.tenant.id;
 report=defaults();
 reportName="";
 workflow="expense";
 threshold=0;
 reviewers:string[]=[];
 enabled=true;
 voteReason="";
 lead:Row|null=null;
 assigned="";
 due=today;
 note="";
 stage="new";
 channel="Email";
 evidence="";
 patient="";
 visit="";
 recipientIds=new Map<string,string>();
 campaignName="";
 message="";
 start="";
 search="";
 more=false;
 offset=0;
 private generation=0;
 constructor(){void this.initialize();}
 t(en:string,ar:string){return this.rtl()?ar:en;}
 label(key:string){return this.prefs.text(key.replace(/([A-Z])/g," $1").replace(/^./,s=>s.toUpperCase()));}
 private fail(e:unknown){this.error.set(e instanceof Error?e.message:this.t("Unable to load this view.","تعذر تحميل البيانات."));}
 private async initialize(){
  this.busy.set(true);
  try{
   this.branches.set((await this.api.post<Page>("/clinic/query",{action:"branches",branch:this.branch})).items);
   this.open("run");
  }catch(e){this.fail(e);this.busy.set(false);}
 }
 private query(action:string,extra:object={},offset=0,branch=this.branch){
  const route=["patient","branches"].includes(action)?"/clinic/query":"/expansion/office/query";
  return this.api.post<Page>(route,{branch,action,...extra,offset});
 }
 private async all(action:string,options:object){
  const items:Row[]=[];
  const branch=this.branch;
  for(let offset=0;;offset+=50){
   const page=await this.query(action,options,offset,branch);
   items.push(...page.items);
   if(!page.more)return items;
  }
 }
 open(name:string){
  this.pane.set(name);this.privateLink.set("");this.feedback.set("");this.error.set("");
  this.patient="";this.search="";this.evidence="";this.visit="";this.lead=null;
  this.reviewers=[];this.voteReason="";this.note="";this.enabled=true;
  this.recipientIds.clear();this.start="";this.campaignName="";this.message="";
  this.visits.set([]);this.patients.set([]);this.staff.set([]);this.overview.set([]);
  void this.load();
 }
 async load(offset=0){
  const seq=++this.generation;
  this.busy.set(true);this.error.set("");this.rows.set([]);this.offset=offset;this.overview.set([]);
  this.more=false;
  const name=this.pane();
  try{
   if(name==="rules"||name==="leads"){
    const staff=await this.all("staff",{});
    if(seq!==this.generation)return;
    this.staff.set(staff);
   }
   const patients=["portal","permission"].includes(name);
   if(patients){this.patient="";this.visit="";this.visits.set([]);this.patients.set([]);this.evidence="";}
   const result=await this.query(patients?"patient":name,{...this.report,channel:this.channel,q:this.search},offset);
   if(seq!==this.generation)return;
   this.more=result.more;
   if(patients){this.patients.set(result.items);return;}
   this.rows.set(result.items);
   if(name==="reports"&&result.items.length){
    const reports=result.items.slice(0,6);
    const page=await this.query("overview",{reports:reports.map(r=>r["id"])});
    if(seq!==this.generation)return;
    this.overview.set(reports.flatMap(report=>{
     const totals=page.items.find(item=>item["id"]===report["id"]);
     return totals?[{report,groups:Number(totals["groups"]),records:Number(totals["records"])}]:[];
    }));
   }
  }catch(e){if(seq===this.generation)this.fail(e);}
  finally{if(seq===this.generation)this.busy.set(false);}
 }
 params(row:Row){
  return {kind:String(row["kind"]||""),status:String(row["status"]||""),dimension:String(row["dimension"]),
   metric:String(row["metric"]),from:String(row["from"]),to:String(row["to"])};
 }
 showReport(row:Row){this.report=this.params(row);this.reportName=String(row["name"]);this.open("run");}
 columns(rows:Row[]){
  return [...new Set(rows.flatMap(r=>Object.keys(r)))].filter(key=>!["id","owner","mine","open","previous","consent"].includes(key));
 }
 cell(row:Row,key:string){
  const val=row[key];
  if(Array.isArray(val))return val.map(id=>this.staff().find(s=>s["id"]===id)?.["name"]||id).join(" → ");
  return val==null?"—":String(val);
 }
 async exportAll(){
  if(this.busy())return;
  this.busy.set(true);
  try{
   const rows=await this.all("run",{...this.report,q:this.search});
   if(rows.length)saveSheet("clinic-report",this.columns(rows),rows);
  }catch(e){this.fail(e);}finally{this.busy.set(false);}
 }
 async choosePatient(){
  this.visit="";this.visits.set([]);this.privateLink.set("");this.evidence="";
  if(this.pane()!=="portal"||!this.patient)return;
  this.busy.set(true);
  try{this.visits.set(await this.all("visits",{patient:this.patient}));}
  catch(e){this.fail(e);}finally{this.busy.set(false);}
 }
 setReviewer(row:Row){
  const id=String(row["id"]);
  this.reviewers=this.reviewers.includes(id)?this.reviewers.filter(x=>x!==id):[...this.reviewers,id];
 }
 eligible(row:Row){
  return row["role"]==="admin"||(this.workflow==="purchase"&&row["role"]==="inventory")||
   (this.workflow==="expense"&&row["role"]==="billing");
 }
 edit(row:Row){
  this.lead=row;this.note=String(row["note"]||"");this.due=String(row["due"]||today);
  this.stage=String(row["stage"]);this.assigned="";
 }
 select(row:Row){
  const id=String(row["id"]),owner=String(row["owner"]);
  if(this.recipientIds.get(owner)===id)this.recipientIds.delete(owner);
  else this.recipientIds.set(owner,id);
 }
 async save(action:string,row?:Row){
  if(this.busy())return;
  const c:Record<string,unknown>={action,branch:this.branch};
  switch(action){
   case "saveReport":Object.assign(c,this.report,{name:this.reportName});break;
   case "rule":Object.assign(c,{workflow:this.workflow,threshold:this.threshold,reviewers:this.reviewers,enabled:this.enabled});break;
   case "approve":case "reject":Object.assign(c,{action:"vote",ticket:row?.["id"],decision:action,step:row?.["step"],reason:this.voteReason});break;
   case "advance":Object.assign(c,{lead:this.lead?.["id"],previous:this.lead?.["previous"],note:this.note,assigned:this.assigned,due:this.due,stage:this.stage});break;
   case "portal":case "revokePortal":Object.assign(c,{patient:this.patient,evidence:this.evidence,visit:this.visit||undefined,
    version:this.visits().find(v=>v["id"]===this.visit)?.["version"]});break;
   case "permission":Object.assign(c,{patient:this.patient,channel:this.channel,evidence:this.evidence,reference:this.evidence,enabled:this.enabled});break;
   case "campaign":Object.assign(c,{channel:this.channel,recipients:[...this.recipientIds.values()],name:this.campaignName,
    start:this.start?new Date(this.start).toISOString():undefined,body:this.message});break;
  }
  this.busy.set(true);this.privateLink.set("");this.error.set("");this.feedback.set("");
  try{
   const res=await this.api.post<{id:string;code?:string}>("/expansion/office/command",c);
   if(res.code)this.privateLink.set(location.origin+"/today#clinic="+res.code);
   this.feedback.set(this.t("Saved","تم الحفظ")+" · "+res.id);
   this.recipientIds.clear();this.lead=null;this.voteReason="";this.evidence="";
   await this.load();
  }catch(e){this.fail(e);}finally{this.busy.set(false);}
 }
}

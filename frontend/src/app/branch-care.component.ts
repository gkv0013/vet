import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

type Row = { id: string } & Record<string, string | number | boolean | string[] | null>;
type Page = { items: Row[]; more: boolean };
type Field = { key: string; type: string; label: string; optional: boolean };
const empty: Page = { items: [], more: false };
const names: Record<string,string> = {
  visits:"Visit queue|طابور الزيارات", stays:"Inpatients|المرضى المنومون", continuing:"Continuing care|استمرار الرعاية",
  chart:"Clinical history|السجل السريري", orders:"Medication orders|أوامر الأدوية", tasks:"Care schedule|جدول الرعاية",
  arrive:"Check in|تسجيل الوصول", call:"Call patient|نداء المريض", begin:"Start consultation|بدء الاستشارة",
  startNote:"Draft consultation|مسودة الاستشارة", revise:"Revise note|تعديل الملاحظة", sign:"Sign note|توقيع الملاحظة",
  addendum:"Add signed clarification|إضافة توضيح موقّع", closeVisit:"Complete visit|إنهاء الزيارة",
  admit:"Admit|تنويم", plan:"Approve discharge plan|اعتماد خطة الخروج", informed:"Record owner discussion|توثيق إبلاغ المالك",
  depart:"Record routine departure|تسجيل الخروج العادي", followed:"Complete follow-up|إنهاء المتابعة",
  schedule:"Schedule care|جدولة الرعاية", dose:"Schedule a dose|جدولة جرعة", administer:"Record medication outcome|تسجيل نتيجة الدواء",
  outcome:"Record care outcome|تسجيل نتيجة الرعاية",
};
const controls: Record<string,[string,string]> = {
  reason:["text","Reason|السبب"], body:["memo","Subjective · history|التاريخ المرضي"],
  objective:["memo","Objective · examination|نتيجة الفحص"], assessment:["memo","Assessment|التقييم"], plan:["memo","Treatment plan|خطة العلاج"],
  ward:["text","Ward|الجناح"], bed:["text","Bed|السرير"], nurse:["nurses","Nurse|الممرض"],
  type:["choice","Care type|نوع الرعاية"], due:["datetime-local","Due on this device|الموعد بتوقيت الجهاز"],
  status:["choice","Outcome|النتيجة"], actual:["datetime-local","Actual time on this device|الوقت الفعلي بتوقيت الجهاز"],
  dose:["text","Quantity per dose|الكمية لكل جرعة"], unit:["text","Unit|الوحدة"], route:["text","Route|طريقة الإعطاء"],
  instructions:["memo","Owner instructions|تعليمات المالك"], medicines:["memo","Reconciled medicines|الأدوية بعد المراجعة"],
  followUp:["memo","Follow-up plan|خطة المتابعة"], assigned:["clinicians","Responsible veterinarian|الطبيب البيطري المسؤول"],
  note:["memo","Note or reason|الملاحظة أو السبب"],
};
const forms: Record<string,string> = {
  startNote:"reason body objective assessment plan", revise:"body objective assessment plan note", addendum:"note",
  admit:"ward bed reason nurse?", schedule:"type due note", dose:"dose unit due note",
  administer:"status actual dose unit route note", outcome:"status actual note",
  plan:"instructions medicines followUp due assigned", informed:"note", depart:"note", followed:"note",
};
const hidden = new Set(["id","name","version","queueVersion","encounterVersion","canSign","mine","patientVersion","orderVersion","visitVersion","planId"]);

@Component({
  standalone:true,
  selector:"vet-branch-care",
  imports:[FormsModule],
  templateUrl:"./branch-care.component.html",
  styleUrls:["./clinical-v2.component.css","./branch-care.component.css"],
})
export class BranchCareComponent {
  private readonly api=inject(ApiService);
  readonly prefs=inject(PreferencesService);
  readonly session=this.api.session()!;
  readonly vet=this.session.user.role==="vet";
  readonly branches=signal<Row[]>([]);
  readonly page=signal<Page>(empty);
  readonly busy=signal(false);
  readonly error=signal("");
  readonly notice=signal("");
  readonly names=names;
  readonly choices=signal<Page>(empty);
  readonly tabs=["visits","stays","continuing"];
  branch=this.session.user.deskBranch||this.session.tenant.id;
  tab="visits";
  parent?: Row;
  back="";
  filter="";
  offset=0;
  row?:Row;
  action="";
  fields:Field[]=[];
  values:Record<string,string>={};
  confirmed=false;
  picker="";
  term="";
  start=0;

  constructor(){ void this.init(); }

  t(pair:string){
    const [en,ar]=pair.split("|");
    return this.prefs.rtl()&&ar?ar:en;
  }

  title(key:string){
    return this.prefs.text(key.replace(/([A-Z])/g," $1").replaceAll("_"," ").replace(/^./,s=>s.toUpperCase()));
  }

  details(row:Row){
    return Object.entries(row).filter(([k,v])=>!hidden.has(k)&&v!==null&&v!=="").map(([k,v])=>({
      label: controls[k]?this.t(controls[k][1]):this.title(k),
      value:Array.isArray(v)?v.join(", ")||"—":typeof v==="boolean"?this.title(v?"yes":"no"):String(v)
    }));
  }

  actions(row:Row):string[]{
    const mine=this.vet&&row["canSign"];
    if(this.tab==="visits"){
      const list=["chart"];
      if(row["state"]==="confirmed") list.push("arrive");
      if(row["queue"]==="waiting") list.push("call");
      if(row["queue"]==="called") list.push("begin");
      if(row["queue"]==="consulting"){
        if(!row["encounter"]&&this.vet&&row["mine"]) list.push("startNote");
        if(mine&&row["encounter"]==="draft") list.push("revise","sign");
        if(mine&&!row["admission"]) list.push("admit");
        if(mine&&row["encounter"]==="signed") list.push("closeVisit");
      }
      if(mine&&row["encounter"]==="signed") list.push("addendum");
      return list;
    }
    if(this.tab==="stays"){
      const list=["chart","tasks","schedule"];
      if(this.vet) list.push("orders","plan");
      if(row["planId"]){
        list.push("informed");
        if(row["ownerInformed"]&&row["prepared"]&&!row["pending"]) list.push("depart");
      }
      return list;
    }
    if(this.tab==="continuing") return this.vet&&row["mine"]&&!row["closed"]?["chart","followed"]:["chart"];
    if(this.tab==="tasks"&&row["status"]==="scheduled"){
      return row["type"]==="medication"?(row["dose"]?["administer"]:[]):["outcome"];
    }
    if(this.tab==="orders"&&this.vet&&row["mine"]) return ["dose"];
    return [];
  }

  options(key:string){
    if(key==="type") return ["observation","feeding","communication","other"];
    return this.action==="administer"&&this.vet?["completed","held","not_performed","cancelled"]:["completed","held","not_performed"];
  }

  private fail(error:unknown){
    this.error.set(error instanceof Error?error.message:this.t("Unable to process the request.|تعذر إتمام الطلب."));
  }

  private async init(){
    this.busy.set(true);
    try{
      const sites=await this.api.post<Page>("/clinic/query",{branch:this.branch,action:"branches"});
      this.branches.set(sites.items);
      await this.refresh();
    }catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }

  private query(action:string,offset:number,q:string,id?:string){
    return this.api.post<Page>("/expansion/ward/query",{branch:this.branch,action,offset,q,id});
  }

  async refresh(offset=0){
    this.busy.set(true);this.page.set(empty);this.offset=offset;this.error.set("");
    try{this.page.set(await this.query(this.tab,offset,this.filter,this.parent?.id));}
    catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }

  open(tab:string,parent?:Row){
    if(this.busy())return;
    this.notice.set("");this.filter="";this.back=this.tab;this.parent=parent;this.tab=tab;
    void this.refresh();
  }

  close(){
    this.action="";this.row=undefined;this.picker="";this.values={};this.confirmed=false;
    this.term="";this.choices.set(empty);this.error.set("");
  }

  select(op:string,row:Row){
    if(["chart","tasks","orders"].includes(op)){this.open(op,row);return;}
    this.close();this.action=op;this.row=row;this.notice.set("");
    const raw=forms[op]||"";
    this.fields=raw.split(" ").filter(Boolean).map(item=>{
      const key=item.replace("?","");
      const [base,label]=controls[key];
      const type=key==="due"&&op==="plan"?"date":base;
      if(type==="clinicians"||type==="nurses")this.picker=type;
      if(op==="revise"&&key!=="note")this.values[key]=String(row[key]??"");
      return {key,type,label:key==="due"&&op==="plan"?"Follow-up date|تاريخ المتابعة":label,optional:item.endsWith("?")};
    });
    if(this.picker)void this.lookup();
  }

  async lookup(offset=0){
    this.busy.set(true);this.start=offset;this.choices.set(empty);this.error.set("");
    this.values[this.picker==="nurses"?"nurse":"assigned"]="";
    try{this.choices.set(await this.query(this.picker,offset,this.term));}
    catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }

  visible(field:Field){
    return this.action!=="administer"||this.values["status"]==="completed"||!["dose","unit","route"].includes(field.key);
  }

  async save(){
    if(!this.row||this.busy()||!this.confirmed)return;
    const row=this.row;
    const target=this.parent||row;
    const body:Record<string,unknown>={
      branch:this.branch,action:this.action,checked:this.confirmed,id:target.id,version:target["version"],
      patientVersion:target["patientVersion"],queueVersion:row["queueVersion"],encounterVersion:row["encounterVersion"],
      planId:row["planId"],
    };
    if(this.tab==="orders") Object.assign(body,{order:row.id,orderVersion:row["version"]});
    if(this.tab==="tasks") Object.assign(body,{task:row.id,taskVersion:row["version"],orderVersion:row["orderVersion"]});
    this.busy.set(true);this.error.set("");
    try{
      for(const field of this.fields){
        if(!this.visible(field))continue;
        const value=(this.values[field.key]||"").trim();
        if(!value&&field.optional)continue;
        if(!value)throw new Error(this.t("Fill in all required fields.|أكمل الحقول المطلوبة."));
        body[field.key]=field.type==="datetime-local"?new Date(value).toISOString():value;
      }
      await this.api.post("/expansion/ward/command",body);
      this.close();
      this.notice.set(this.t("Saved. Review the updated record.|تم الحفظ. راجع السجل المحدث."));
      if(this.parent){this.tab=this.back;this.parent=undefined;this.filter="";this.offset=0;}
      await this.refresh(this.offset);
    }catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }
}

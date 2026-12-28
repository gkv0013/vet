import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

type Row = Record<string, unknown>;
type Page = { items: Row[]; more: boolean };
interface Receipt { id:string; name:string; method:string; available:string; }
const sections: Record<string,string> = {
  claims:"Submit claims|إرسال المطالبات",
  receivables:"Claim collections|تحصيل المطالبات",
  credits:"Split refunds|استرداد موزع",
  refunds:"Refund history|سجل الاسترداد",
  transfers:"Currency transfers|تحويل العملات",
  payouts:"Payroll instructions|أوامر الرواتب",
  queue:"Provider status|حالة الطلبات",
};
const actions: Record<string,string> = {
  claims:"Queue authorized claim|جدولة المطالبة المعتمدة",
  receivables:"Record insurance receipt|تسجيل تحصيل التأمين",
  credits:"Record completed refunds|تسجيل المبالغ المستردة",
  transfers:"Post both transfer legs|ترحيل طرفي التحويل",
  payouts:"Queue bank instruction|إرسال الأمر إلى قائمة الانتظار",
  queue:"Cancel pending request|إلغاء الطلب المعلق",
};
const names: Record<string,string> = {
  name:"Name|الاسم",invoice:"Invoice|الفاتورة",amount:"Amount|المبلغ",remaining:"Remaining|المتبقي",
  received:"Received|المستلم",currency:"Currency|العملة",approved:"Approved|المعتمد",date:"Date|التاريخ",
  total:"Total|الإجمالي",reference:"Reference|المرجع",status:"Status|الحالة",result:"Result|النتيجة",
  type:"Type|النوع",parts:"Receipts|الإيصالات",reason:"Reason|السبب",to:"To|إلى",rate:"Rate|السعر",
  receivedCurrency:"Destination currency|عملة الوجهة",period:"From|من",through:"Through|حتى",net:"Net|الصافي",
  withheld:"Deductions|الاستقطاعات",employer:"Employer|صاحب العمل",settled:"Paid|المدفوع",
};
const commands: Record<string,string> = {
  claims:"queueClaim",receivables:"collectClaim",credits:"splitRefund",
  transfers:"fxTransfer",payouts:"queuePayout",queue:"cancelRequest"
};
const liabilities = [
  {purpose:"payNet",field:"net",label:"Net pay|صافي الأجر"},
  {purpose:"payDeductions",field:"withheld",label:"Deductions|الاستقطاعات"},
  {purpose:"payEmployer",field:"employer",label:"Employer contributions|مساهمات صاحب العمل"},
];
const empty = () => ({ account:"",destination:"",destinationAccount:"",amount:"",received:"",rate:"",
  reference:"",reason:"",purpose:"payNet",confirmed:false });

@Component({
  selector:"vet-settlements", standalone:true, imports:[FormsModule],
  templateUrl:"./settlements.component.html",styleUrl:"./clinic.component.css"
})
export class SettlementsComponent {
  private readonly api=inject(ApiService);
  readonly rtl=inject(PreferencesService).rtl;
  readonly session=this.api.session()!;
  readonly admin=this.session.user.role==="admin";
  readonly tabs=Object.keys(sections).filter(s=>this.admin||!["transfers","payouts"].includes(s));
  readonly sections=sections;
  readonly actions=actions;
  readonly labels=names;
  readonly busy=signal(false);
  readonly error=signal("");
  readonly feedback=signal("");
  readonly rows=signal<Row[]>([]);
  readonly branches=signal<Row[]>([]);
  readonly accounts=signal<Row[]>([]);
  readonly receiving=signal<Row[]>([]);
  branch=this.session.user.deskBranch||this.session.tenant.id;
  tab="claims";
  offset=0;
  more=false;
  selected:Row|null=null;
  fields=empty();
  allocations: Record<string,string>={};
  columns:string[]=[];
  constructor(){void this.open("claims");}
  t(label:string){const [en,ar]=label.split("|");return this.rtl()&&ar?ar:en;}
  currency(branch:string){return this.branches().find(r=>r["id"]===branch)?.["currency"];}
  get receipts(){return (this.selected?.["payments"]??[]) as Receipt[];}
  unpaid(row:Row){
    const settled=String(row["settled"]??"").split(", ");
    return liabilities.filter(item=>Number(row[item.field])>0&&!settled.includes(item.purpose));
  }
  get due(){return this.selected?.[liabilities.find(x=>x.purpose===this.fields.purpose)?.field??""];}
  eligible(row:Row){
    switch(this.tab){
      case "credits":return Array.isArray(row["payments"])&&row["payments"].length>1;
      case "queue":return row["status"]==="queued";
      case "payouts":return row["status"]==="posted"&&this.unpaid(row).length>0;
      case "receivables":return Number(row["remaining"])>0;
      default:return this.tab==="claims";
    }
  }
  choose(row:Row|null){
    this.selected=row;this.fields=empty();this.allocations={};this.error.set("");this.feedback.set("");
    if(row&&this.tab==="payouts")this.fields.purpose=this.unpaid(row)[0]?.purpose??"";
    this.receiving.set([]);
  }
  private fail(e:unknown){this.error.set(e instanceof Error?e.message:this.t("Could not finish.|تعذر التنفيذ."));}
  private async options(action:string,branch:string){
    const data:Row[]=[];
    for(let offset=0;;offset+=50){
      const page=await this.api.post<Page>("/clinic/query",{action,branch,offset});
      data.push(...page.items);
      if(!page.more)return action==="branches"?data:data.filter(r=>r["currency"]===this.currency(branch));
    }
  }
  async destinationChanged(){
    this.fields.destinationAccount="";this.receiving.set([]);this.error.set("");
    if(!this.fields.destination)return;
    this.busy.set(true);
    try{this.receiving.set(await this.options("accountList",this.fields.destination));}
    catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
  async open(tab:string,offset=0){
    this.busy.set(true);this.tab=tab;this.offset=offset;this.more=false;this.rows.set([]);
    this.choose(null);this.accounts.set([]);
    try{
      if(!this.branches().length)this.branches.set(await this.options("branches",this.branch));
      if(["payouts","transfers"].includes(tab))this.accounts.set(await this.options("accountList",this.branch));
      const page=await this.api.post<Page>("/expansion/settlements/query",{branch:this.branch,action:tab,offset});
      this.columns=Object.keys(names).filter(k=>page.items.some(r=>k in r));
      this.rows.set(page.items);this.more=page.more;
    }catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
  async save(){
    if(this.busy()||!this.fields.confirmed)return;
    const row=this.selected;
    const f=this.fields;
    const payload:Row={action:commands[this.tab],branch:this.branch,id:row?.["id"],version:row?.["version"],
      reference:f.reference.trim(),confirmed:true};
    if(this.tab==="transfers")Object.assign(payload,{account:f.account,destination:f.destination,
      destinationAccount:f.destinationAccount,amount:f.amount,received:f.received,rate:f.rate});
    if(this.tab==="receivables")Object.assign(payload,{amount:f.amount,remaining:row?.["remaining"]});
    if(this.tab==="credits")Object.assign(payload,{reason:f.reason,legs:this.receipts.filter(r=>this.allocations[r.id])
      .map(r=>({payment:r.id,amount:this.allocations[r.id]}))});
    if(this.tab==="payouts")Object.assign(payload,{account:f.account,amount:this.due,purpose:f.purpose});
    this.error.set("");this.feedback.set("");this.busy.set(true);
    try{
      const saved=await this.api.post<{id:string}>("/expansion/settlements/command",payload);
      await this.open(["claims","payouts"].includes(this.tab)?"queue":this.tab);
      this.feedback.set(this.t("Saved|تم الحفظ")+" · "+saved.id);
    }catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
}

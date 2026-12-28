import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

interface Option {id:string; name:string}
interface Entry extends Option {
  available:number; expiry:string; code:string; lot:string; quantity:number;
  source:string; bill:string; description:string; line_no:number; invoice:string;
  version:number; price:string; issued:string; units:number; state:string;
  payments:{id:string; label:string; method:string}[];
  label:string; currency:string; total:string; date:string; signature:string;
  lines:{name:string; qty:number; price:number; total:number; tax:number}[];
  method?:string; payment?:string; reference?:string; intent?:string; taken?:boolean;
}
interface Page { items:Entry[]; more:boolean }
type Mode = "retail"|"walkins"|"reconcile"|"credits"|"terminal";

@Component({
  selector:"vet-checkout-v2",
  standalone:true,
  imports:[FormsModule],
  templateUrl:"./checkout-v2.component.html",
  styles:[`
    :host{display:block;min-width:0}
    .row{display:flex;flex-wrap:wrap;align-items:center;gap:.7rem;margin-block:.8rem}
    label{display:grid;gap:.4rem}
    input,select{max-width:100%;min-height:2.7rem;border:1px solid #a8c7bd;border-radius:.6rem;padding:.6rem;font:inherit}
    input[type=number]{width:6em}
    article{padding:1rem;border:1px solid #c5dbd5;border-radius:.8rem;margin-block:.6rem;overflow-wrap:anywhere}
    p{white-space:pre-wrap}
    @media print{section> :not(.receipt){display:none}.receipt{border:0}}
  `]
})
export class CheckoutV2Component {
  private readonly api=inject(ApiService);
  private readonly session=this.api.session()!;
  readonly rtl=inject(PreferencesService).rtl;
  readonly pages:[Mode,string,string][]=[
    ["terminal","Card terminal","جهاز الدفع"],
    ["retail","Walk-in sale","بيع مباشر"],["walkins","Receipt history","سجل الإيصالات"],
    ["reconcile","Match prior invoices","مطابقة الفواتير السابقة"],["credits","Return credits","أرصدة الإرجاع"]
  ];
  branch=this.session.user.deskBranch||this.session.tenant.id;
  branches=signal<Option[]>([]);
  mode:Mode="retail";
  busy=signal(false);
  error=signal("");
  saved=signal("");
  page=signal<Page>({items:[],more:false});
  receipt=signal<Entry|null>(null);
  selected:Entry|null=null;
  patient:Entry|null=null;
  cart:{lot:string;name:string;qty:number;available:number}[]=[];
  search="";
  offset=0;
  method="Cash";
  reference="";
  reason="";
  payment="";

  constructor(){void this.start();}
  t(en:string,ar:string){return this.rtl()?ar:en;}
  private fail(e:unknown){this.error.set(e instanceof Error?e.message:this.t("Request failed","فشل الطلب"));}
  private query(action:string, filters:object={}, directory=false){
    const path=directory?"/clinic/query":"/expansion/checkout/query";
    return this.api.post<Page>(path,{action,branch:this.branch,...filters});
  }
  private async start(){
    try{this.branches.set((await this.query("branches",{},true)).items);await this.load();}
    catch(e){this.fail(e);}
  }
  open(mode:Mode){
    this.mode=mode;this.patient=null;this.cart=[];this.search="";this.method="Cash";
    this.receipt.set(null);this.saved.set("");this.reference="";void this.load();
  }
  async load(offset=0){
    this.busy.set(true);this.error.set("");this.offset=offset;this.select(null);
    this.page.set({items:[],more:false});
    const lookup=this.mode==="reconcile"&&!this.patient;
    try{
      this.page.set(await this.query(lookup?"patient":this.mode,{offset,q:this.search,patient:this.patient?.id},lookup));
    }catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }
  select(row:Entry|null){
    this.selected=row;this.reason="";this.payment="";this.reference="";
    if(!row)return;
    if(this.mode==="retail"){
      this.receipt.set(null);this.saved.set("");
      const existing=this.cart.find(x=>x.lot===row.id);
      if(existing)existing.qty=Math.min(existing.qty+1,row.available);
      else this.cart.push({lot:row.id,name:row.name+" · "+row.lot,qty:1,available:row.available});
    }else if(this.mode==="walkins")this.receipt.set(row);
    else if(this.mode==="reconcile"&&!this.patient){
      this.patient=row;this.search="";void this.load();
    }
  }
  private sale(){
    return {cart:this.cart.map(({lot,qty})=>({lot,qty}))};
  }
  async review(){
    if(this.busy())return;
    this.busy.set(true);this.receipt.set(null);this.error.set("");
    try{this.receipt.set((await this.query("preview",this.sale())).items[0]);}
    catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }
  async post(action:"checkout"|"match"|"unrelated"|"refund"|"terminal"|"cancelTerminal"){
    if(this.busy())return;
    this.busy.set(true);this.error.set("");this.saved.set("");
    const entry=this.selected;
    const payload=action==="terminal"?{invoice:entry?.id,version:entry?.version}
      : action==="cancelTerminal"?{intent:entry?.intent}
      : action==="checkout"
      ? {...this.sale(),signature:this.receipt()?.signature,method:this.method,reference:this.reference}
      : action==="refund"
        ? {proposal:entry?.id,payment:this.payment,reference:this.reference,reason:this.reason,version:entry?.version}
        : {source:entry?.source,invoice:entry?.invoice,version:entry?.version,line:entry?.line_no,reason:this.reason,patient:this.patient?.id};
    try{
      const result=await this.api.post<Entry>("/expansion/checkout/command",{action,branch:this.branch,...payload});
      if(action==="checkout"){this.cart=[];this.receipt.set(result);}
      this.saved.set(this.t("Recorded","تم التسجيل")+" · "+(result.label||result.invoice||result.id));
      await this.load();
    }catch(e){this.fail(e);}
    finally{this.busy.set(false);}
  }
  print(){window.print();}
}

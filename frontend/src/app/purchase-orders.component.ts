import { Component, inject, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { ApiService } from "./api.service";
import { PreferencesService } from "./preferences.service";

type Row = Record<string, string | number | null>;
type Page = { items: Row[]; more: boolean };
type Draft = { product: string; name: string; quantity: number; price: string };
type Receipt = { id: string; quantity: number; batch: string; through: string; remaining: number; name: string };
const labels: Record<string,string> = {
  orders:"Purchase orders|أوامر الشراء",balances:"Supplier balances|أرصدة الموردين",
  products:"Select products|اختر المنتجات",suppliers:"Select supplier|اختر المورد",
  lines:"Order lines|بنود الطلب",lots:"Received batches|الدفعات المستلمة",history:"Order history|سجل الطلب",
  create:"Create draft|إنشاء مسودة",approve:"Approve order|اعتماد الطلب",cancel:"Cancel draft|إلغاء المسودة",
  match:"Match supplier bill|مطابقة فاتورة المورد",pay:"Record payment|تسجيل الدفع",
  receive:"Receive items|استلام الأصناف",return:"Return to supplier|إرجاع إلى المورد",
  draft:"Draft|مسودة",approved:"Approved|معتمد",partial:"Part received|استلام جزئي",
  received:"Received|مستلم",matched:"Matched|تمت المطابقة",partPaid:"Part paid|مدفوع جزئياً",
  settled:"Settled|مسدد",returned:"Returned|مرتجع",cancelled:"Cancelled|ملغى",
  supplier:"Supplier|المورد",reference:"Reference|المرجع",name:"Name|الاسم",code:"Code|الرمز",
  review:"Review|المراجعة",currency:"Currency|العملة",ordered:"Ordered|المطلوب",
  net:"Net receipts|صافي الاستلام",delivered:"Delivered|المستلم",billed:"Billed|المفوتر",
  due:"Due|المستحق",paid:"Paid|المدفوع",amount:"Amount|المبلغ",status:"Status|الحالة",
  date:"Date|التاريخ",remaining:"Open units|المتبقي",position:"Line|البند",price:"Unit cost|تكلفة الوحدة",
  batch:"Batch|الدفعة",through:"Expiry|الصلاحية",eligible:"Returnable|قابل للإرجاع",
  quantity:"Units|الوحدات",state:"State|الحالة",action:"Action|الإجراء",note:"Note|ملاحظة",
  created:"Created|تاريخ الإنشاء",staff:"Staff|الموظف",available:"Available|متاح",recalled:"Recalled|مسحوب",
  rejected:"Rejected|مرفوض", pending:"Pending|قيد الانتظار",
};

@Component({
  standalone:true, selector:"vet-purchase-orders", imports:[FormsModule],
  templateUrl:"./purchase-orders.component.html", styleUrls:["./clinic.component.css","./purchase-orders.component.css"],
})
export class PurchaseOrdersComponent {
  private readonly api=inject(ApiService);
  readonly rtl=inject(PreferencesService).rtl;
  readonly session=this.api.session()!;
  readonly admin=this.session.user.role==="admin";
  readonly stock=this.admin||this.session.user.role==="inventory";
  readonly finance=this.admin||this.session.user.role==="billing";
  readonly branches=signal<Row[]>([]);
  readonly busy=signal(false);
  readonly error=signal("");
  readonly message=signal("");
  readonly rows=signal<Row[]>([]);
  readonly order=signal<Row|null>(null);
  branch=this.session.user.deskBranch||this.session.tenant.id;
  draft:Draft[]=[];
  supplier:Row|null=null;
  receipt:Receipt[]=[];
  lot:Row|null=null;
  tab="orders";
  action="";
  q="";
  offset=0;
  more=false;
  reference="";
  note="";
  amount="";
  quantity=1;
  confirmed=false;
  readonly numeric=Number;

  constructor(){void this.initialize();}
  t(s:string){const parts=(labels[s]||s).split("|");return this.rtl()&&parts[1]?parts[1]:parts[0];}
  value(row:Row,key:string){
    const val=row[key];
    return val===null?"—":["state","status","review","action"].includes(key)?this.t(String(val)):String(val);
  }
  keys(){return Object.keys(this.rows()[0]||{}).filter(k=>!["id","version","snapshot"].includes(k));}
  private fail(e:unknown){this.error.set(e instanceof Error?e.message:this.t("Request failed.|تعذر تنفيذ الطلب."));}
  private query(action:string,extra:object={}){
    return this.api.post<Page>("/expansion/supply/query",{action,branch:this.branch,...extra});
  }
  private async initialize(){
    this.busy.set(true);
    try{
      const branches:Row[]=[];
      for(let offset=0;;offset+=50){
        const page=await this.api.post<Page>("/clinic/query",{branch:this.branch,action:"branches",offset});
        branches.push(...page.items);
        if(!page.more)break;
      }
      this.branches.set(branches);
      await this.load();
    }catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
  navigate(tab:string){
    this.message.set("");this.order.set(null);this.draft=[];this.supplier=null;
    this.prepare(tab==="suppliers"?"create":"");
    this.change(tab);
  }
  change(tab:string){this.tab=tab;this.q="";void this.load();}
  async load(offset=0){
    this.busy.set(true);this.error.set("");this.rows.set([]);this.more=false;this.offset=offset;
    if(this.action!=="create")this.prepare("");
    try{
      const page=await this.query(this.tab,{q:this.q,offset,id:this.order()?.["id"]});
      this.rows.set(page.items);this.more=page.more;
    }catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
  choose(row:Row){
    if(this.tab==="orders"){this.order.set(row);this.message.set("");this.change("lines");}
    else if(this.tab==="suppliers"){this.supplier=row;this.change("products");}
    else if(this.tab==="products"){
      this.draft.push({product:String(row["id"]),name:row["name"]+" · "+row["code"],price:"",quantity:1});
    }else if(this.tab==="lots"){this.prepare("return");this.lot=row;}
  }
  already(row:Row){return this.draft.some(line=>line.product===row["id"]);}
  total(){return this.draft.reduce((n,l)=>n+l.quantity*Number(l.price),0);}
  validDraft(){return this.supplier&&this.draft.length>0&&this.draft.every(l=>Number.isInteger(l.quantity)&&l.quantity>0&&Number(l.price)>0);}
  validReceipt(){return this.receipt.some(l=>l.quantity>0)&&this.receipt.every(l=>!l.quantity||
    (l.quantity>0&&Number.isInteger(l.quantity)&&l.quantity<=l.remaining&&l.batch.trim()&&l.through));}
  prepare(action:string){
    this.action=action;this.confirmed=false;this.reference="";this.note="";this.amount="";this.quantity=1;this.lot=null;
    this.receipt=action==="receive"?this.rows().filter(l=>Number(l["remaining"])>0).map(l=>({
      id:String(l["id"]),quantity:0,batch:"",through:"",remaining:Number(l["remaining"]),name:l["code"]+" · "+l["name"],
    })):[];
  }
  canPost(){
    if(this.busy()||!this.confirmed)return false;
    if(this.action==="approve")return true;
    if(this.action==="cancel")return this.note.trim().length>=2;
    if(this.reference.trim().length<2)return false;
    if(this.action==="create")return this.validDraft();
    if(this.note.trim().length<2)return false;
    if(this.action==="receive")return this.validReceipt();
    if(this.action==="return")return Number.isInteger(this.quantity)&&this.quantity>0&&this.quantity<=Number(this.lot?.["eligible"]);
    return Number(this.amount)>0;
  }
  async post(){
    if(!this.canPost())return;
    const target=this.order();
    const body:Record<string,unknown>={action:this.action,branch:this.branch,reference:this.reference.trim(),
      note:this.note.trim(),confirmed:this.confirmed,id:target?.["id"],snapshot:target?.["snapshot"]};
    switch(this.action){
      case "create":
        body["supplier"]=this.supplier?.["id"];
        body["lines"]=this.draft.map(({product,quantity,price})=>({product,quantity,price}));
        break;
      case "receive":
        body["lines"]=this.receipt.filter(l=>l.quantity>0).map(({id,quantity,batch,through})=>({id,quantity,batch,through}));
        break;
      case "return":
        body["lot"]=this.lot?.["id"];body["version"]=this.lot?.["version"];body["quantity"]=this.quantity;
        break;
      case "match":case "pay": body["amount"]=this.amount.trim();break;
    }
    this.busy.set(true);this.error.set("");this.message.set("");
    try{
      const res=await this.api.post<{id:string;order?:string}>("/expansion/supply/command",body);
      this.message.set(this.t("Saved|تم الحفظ")+" · "+(target?.["reference"]||body["reference"]));
      this.prepare("");this.draft=[];this.supplier=null;this.order.set(null);this.rows.set([]);this.q="";this.tab="orders";
      const updated=await this.query("orders",{id:res.order||res.id});
      if(updated.items.length){this.order.set(updated.items[0]);this.tab="lines";}
      await this.load();
    }catch(e){this.fail(e);}finally{this.busy.set(false);}
  }
}

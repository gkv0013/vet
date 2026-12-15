import { Component, inject, input, OnInit, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { PreferencesService } from "./preferences.service";
import { ApiService } from "./api.service";

interface Site {name:string;body:string;day:string;type?:string;expires?:string}

@Component({
 selector:"vet-clinic-public",
 standalone:true,imports:[FormsModule],
 styles:[`main{max-width:37rem;padding:clamp(1rem,4vw,3rem);margin:5vh auto}p{white-space:pre-wrap;overflow-wrap:anywhere}form,label{display:grid;gap:.5rem}form{gap:1rem}input,textarea{padding:.8rem;border-radius:.6rem;border:1px solid #91b8ac;font:inherit;min-width:0}`],
 template:`
 <main class="panel" [attr.dir]="rtl()?'rtl':'ltr'">
  @if(site();as page){
   <h1>{{page.name}}</h1>
   <p>{{page.body}}</p>
   @if(done()){
    @if(page.type==="decision"){
      <p role="status">{{rtl()?"تم تسجيل القرار للمراجعة.":"Your decision was recorded for review."}}</p>
    }@else{
      <p role="status">{{rtl()?"تم استلام الطلب. انتظر تأكيد العيادة.":"Request received. Wait for the clinic to confirm the appointment."}}</p>
    }
   }@else if(page.type==="decision"){
    <form (ngSubmit)="send()" ngNativeValidate>
     <label>{{rtl()?"القرار":"Your decision"}}
      <select name="decision" [(ngModel)]="decision" required>
       <option value="">—</option><option value="authorized">{{rtl()?"أوافق":"I authorize the described procedure"}}</option>
       <option value="declined">{{rtl()?"أرفض":"I decline"}}</option>
      </select>
     </label>
     <label>{{rtl()?"الاسم الكامل":"Type your full name"}}<input [(ngModel)]="signer" name="signer" required minlength="2" maxlength="100"></label>
     <label><input type="checkbox" name="confirm" required [(ngModel)]="confirm">{{rtl()?"أؤكد قراري وصلاحيتي لاتخاذه.":"I confirm my decision and authority to make it."}}</label>
     <button class="button primary" [disabled]="busy()">{{rtl()?"تسجيل القرار":"Record decision"}}</button>
    </form>
   }@else{
    <h2>{{rtl()?"طلب موعد":"Request an appointment"}}</h2>
    <form (ngSubmit)="send()" ngNativeValidate>
     <label>{{rtl()?"اسم المالك":"Owner name"}}<input name="name" [(ngModel)]="data.name" required maxlength="100"></label>
     <label>{{rtl()?"الهاتف أو البريد الإلكتروني":"Phone or email"}}<input name="contact" [(ngModel)]="data.contact" required maxlength="160" minlength="5"></label>
     <label>{{rtl()?"اسم الحيوان":"Animal name"}}<input name="animal" [(ngModel)]="data.animal" required maxlength="100"></label>
     <label>{{rtl()?"اليوم المفضل":"Preferred day"}}<input type="date" [min]="page.day" name="day" [(ngModel)]="data.day" required></label>
     <label>{{rtl()?"الخدمة المطلوبة":"Requested service"}}<textarea name="reason" rows="3" [(ngModel)]="data.reason" maxlength="400" required></textarea></label>
     <label><input type="checkbox" name="consent" [(ngModel)]="data.consent" required>{{rtl()?"أوافق على تواصل العيادة معي بخصوص هذا الطلب":"The clinic may contact me about this request."}}</label>
     <button class="button primary" [disabled]="busy()">{{rtl()?"إرسال الطلب":"Send request"}}</button>
    </form>
   }
  }
  @if(error()){<p class="notice danger" role="alert">{{error()}}</p>}
  <a href="/">{{rtl()?"دخول الموظفين":"Staff sign-in"}}</a>
 </main>`
})
export class ClinicPublicComponent implements OnInit{
 readonly code=input.required<string>();
 private readonly api=inject(ApiService);
 readonly rtl=inject(PreferencesService).rtl;
 readonly site=signal<Site|null>(null);
 readonly done=signal(false);
 readonly busy=signal(false);
 readonly error=signal("");
 decision="";
 signer="";
 confirm=false;
 data={name:"",contact:"",animal:"",day:"",reason:"",consent:false,key:crypto.randomUUID()};
 async ngOnInit(){
  try{this.site.set(await this.api.post<Site>("/clinic/public",{action:"page",code:this.code()}));}
  catch{this.error.set(this.rtl()?"هذه الصفحة غير متاحة.":"This page is unavailable. Contact the clinic.");}
 }
 async send(){
  if(this.busy()||this.done())return;
  this.busy.set(true);this.error.set("");
  try{
   const payload=this.site()?.type==="decision"
    ? {action:"decide",signer:this.signer,decision:this.decision,confirm:this.confirm}
    : {action:"request",...this.data};
   await this.api.post("/clinic/public",{code:this.code(),...payload});
   this.done.set(true);
  }catch(e){this.error.set(e instanceof Error?e.message:"Unable to submit the request.");}
  finally{this.busy.set(false);}
 }
}

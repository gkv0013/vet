import { Component, inject, input, OnInit, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { PreferencesService } from "./preferences.service";
import { ApiService } from "./api.service";
import { OwnerBookingComponent } from "./booking.component";

interface Site {
 name:string;body:string;day:string;type?:string;expires?:string;currency?:string;
 appointments?:{service:string;starts:string;status:string}[];
 summaries?:{label:string;summary:string}[];
 invoices?:{label:string;due:string}[];
}

@Component({
 selector:"vet-clinic-public",
 standalone:true,imports:[FormsModule,OwnerBookingComponent],
 styles:[`main{max-width:37rem;padding:clamp(1rem,4vw,3rem);margin:5vh auto}p{white-space:pre-wrap;overflow-wrap:anywhere}form,label{display:grid;gap:.5rem}form{gap:1rem}input,textarea{padding:.8rem;border-radius:.6rem;border:1px solid #91b8ac;font:inherit;min-width:0}`],
 template:`
 <main class="panel" [attr.dir]="rtl()?'rtl':'ltr'">
  @if(site();as page){
   <h1>{{page.name}}</h1>
   <p>{{page.body}}</p>
   @if(page.type==='portal'){
    <h2>{{rtl()?"المواعيد":"Upcoming appointments"}}</h2>
    @for(a of page.appointments;track $index){<p>{{a.service}} · {{a.starts}} · {{a.status}}</p>}
    @empty{<p>{{rtl()?"لا توجد مواعيد قادمة":"No upcoming appointments"}}</p>}
    @if(page.summaries?.length){<h2>{{rtl()?"ملخصات الزيارات":"Shared visit summaries"}}</h2>
     @for(s of page.summaries;track $index){<p><strong>{{s.label}}</strong></p><p>{{s.summary}}</p>}}
    @if(page.invoices?.length){<h2>{{rtl()?"المبالغ المستحقة":"Invoice balances"}}</h2>
     @for(i of page.invoices;track $index){<p>{{i.label}} · {{page.currency}} {{i.due}}</p>}}
    <vet-owner-booking [invitation]="code()" (back)="exit()" />
   }@else if(done()){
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
 exit(){location.replace("/");}
 data={name:"",contact:"",animal:"",day:"",reason:"",consent:false,key:crypto.randomUUID()};
 async ngOnInit(){
  try{
   const site=await this.api.post<Site>("/clinic/public",{action:"page",code:this.code()});
   this.site.set(site);
   if(site.type==="portal" && site.expires){
    const lifetime=Math.min(300000,Date.parse(site.expires)-Date.now());
    setTimeout(()=>{this.site.set(null);this.error.set(this.rtl()?"انتهت الجلسة":"Session ended. Reopen an active link to continue.");},Math.max(lifetime,0));
   }
  }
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

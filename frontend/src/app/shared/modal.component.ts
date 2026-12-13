import {
  AfterViewInit,
  Component,
  ElementRef,
  EventEmitter,
  OnDestroy,
  Output,
  ViewChild,
} from "@angular/core";
let dialogSequence = 0;
@Component({
  selector: "vet-modal",
  standalone: true,
  template: `<dialog
    #dialog
    class="workspace-dialog"
    (cancel)="cancel($event)"
    (click)="backdrop($event)"
  >
    <ng-content />
  </dialog>`,
})
export class ModalComponent implements AfterViewInit, OnDestroy {
  private readonly opener =
    document.activeElement instanceof HTMLElement
      ? document.activeElement
      : null;
  @ViewChild("dialog") dialog!: ElementRef<HTMLDialogElement>;
  @Output() closed = new EventEmitter<void>();
  private feedback?: MutationObserver;
  ngAfterViewInit(): void {
    const dialog = this.dialog.nativeElement;
    const heading = dialog.querySelector("h2");
    if (heading) {
      heading.id = heading.id || `dialog-${++dialogSequence}`;
      dialog.setAttribute("aria-labelledby", heading.id);
    }
    dialog.showModal();
    // Keep validation feedback visible when the action row stays pinned.
    this.feedback = new MutationObserver((changes) => {
      const alert = dialog.querySelector<HTMLElement>('[role="alert"]');
      if (
        !alert ||
        !changes.some(
          (c) =>
            alert.contains(c.target) ||
            Array.from(c.addedNodes).some((node) => node.contains(alert)),
        )
      )
        return;
      alert.setAttribute("tabindex", "-1");
      alert.focus({ preventScroll: true });
      alert.scrollIntoView?.({ block: "center", inline: "nearest" });
    });
    this.feedback.observe(dialog, {
      childList: true,
      subtree: true,
      characterData: true,
    });
  }
  cancel(event: Event): void {
    event.preventDefault();
    this.closed.emit();
  }
  ngOnDestroy(): void {
    this.feedback?.disconnect();
    this.dialog?.nativeElement.close();
    queueMicrotask(() => {
      if (this.opener?.isConnected) this.opener.focus({ preventScroll: true });
    });
  }
  backdrop(event: MouseEvent): void {
    if (event.target === this.dialog.nativeElement) {
      const r = this.dialog.nativeElement.getBoundingClientRect();
      if (
        event.clientX < r.left ||
        event.clientX > r.right ||
        event.clientY < r.top ||
        event.clientY > r.bottom
      )
        this.closed.emit();
    }
  }
}

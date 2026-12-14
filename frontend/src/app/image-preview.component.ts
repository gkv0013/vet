import { TranslatePipe } from "./translate.pipe";
import { Component, DestroyRef, inject, signal } from "@angular/core";
import { maxStudyBytes, readImage } from "./local-media";

@Component({
  imports: [TranslatePipe],
  selector: "vet-image-preview",
  standalone: true,
  template: `
    <section class="summary">
      <label>{{ 'Preview a fictional DICOM image' | tr }}
        <input type="file" accept=".dcm,application/dicom" (change)="load($event, image)" />
      </label>
      <small>{{ 'Local preview only. Check the file matches this case. No upload, attachment, measurements or diagnostic interpretation.' | tr }}</small>
      <p role="status">{{ status() | tr }}</p>
      <canvas #image width="0" height="0" [attr.aria-label]="'Local monochrome preview' | tr"></canvas>
    </section>
  `,
  styles: [`canvas { max-width:100%; height:auto; display:block } input {max-width:100%}
    @media print { :host {display:none} }`],
})
export class ImagePreviewComponent {
  readonly status = signal("");
  private sequence = 0;
  private readonly destroy = inject(DestroyRef);
  async load(event: Event, canvas: HTMLCanvasElement) {
    const input = event.target as HTMLInputElement;
    const file = input.files?.[0];
    if (!file) return;
    const id = ++this.sequence;
    input.value = "";
    canvas.width = canvas.height = 0;
    this.status.set("Reading file…");
    try {
      if (file.size > maxStudyBytes) throw Error("Choose a file up to 24 MB.");
      const buffer = await file.arrayBuffer();
      if (id !== this.sequence || this.destroy.destroyed) return;
      const {width, height, values} = readImage(buffer);
      const ctx = canvas.getContext("2d");
      if (!ctx) throw Error("Preview unavailable.");
      canvas.width = width;
      canvas.height = height;
      const raster = ctx.createImageData(width, height);
      for (let i = 0; i < values.length; i++) {
        const j = 4 * i;
        raster.data[j] = raster.data[j+1] = raster.data[j+2] = values[i];
        raster.data[j+3] = 255;
      }
      ctx.putImageData(raster, 0, 0);
      this.status.set(width + " × " + height + " · raw intensity");
    } catch (error) {
      if (id === this.sequence && !this.destroy.destroyed)
        this.status.set(error instanceof Error ? error.message : "Cannot read this file.");
    }
  }
}

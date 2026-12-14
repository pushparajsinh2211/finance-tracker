import { CommonModule } from '@angular/common';
import {
  Component,
  ElementRef,
  forwardRef,
  HostListener,
  Input
} from '@angular/core';
import { ControlValueAccessor, NG_VALUE_ACCESSOR } from '@angular/forms';

interface MonthOption {
  value: string;
  shortLabel: string;
  longLabel: string;
  selected: boolean;
  current: boolean;
  disabled: boolean;
}

@Component({
  selector: 'app-month-picker',
  standalone: true,
  imports: [CommonModule],
  templateUrl: './month-picker.component.html',
  styleUrls: ['./month-picker.component.css'],
  providers: [{
    provide: NG_VALUE_ACCESSOR,
    useExisting: forwardRef(() => MonthPickerComponent),
    multi: true
  }]
})
export class MonthPickerComponent implements ControlValueAccessor {
  @Input() inputId = 'financehub-month-picker';
  @Input() placeholder = 'Select a month';
  @Input() dialogLabel = 'Choose month';
  @Input() min = '';
  @Input() max = '';
  @Input() allowClear = false;

  value = '';
  isOpen = false;
  isDisabled = false;
  viewYear = new Date().getFullYear();

  private onChange: (value: string) => void = () => {};
  private onTouched: () => void = () => {};

  constructor(private readonly elementRef: ElementRef<HTMLElement>) {}

  get displayValue(): string {
    const parsed = this.parseValue(this.value);
    return parsed
      ? new Intl.DateTimeFormat('en-IN', { month: 'long', year: 'numeric' }).format(parsed)
      : '';
  }

  get months(): MonthOption[] {
    const currentValue = this.toValue(new Date());

    return Array.from({ length: 12 }, (_, monthIndex) => {
      const date = new Date(this.viewYear, monthIndex, 1);
      const value = this.toValue(date);
      return {
        value,
        shortLabel: new Intl.DateTimeFormat('en-IN', { month: 'short' }).format(date),
        longLabel: new Intl.DateTimeFormat('en-IN', { month: 'long', year: 'numeric' }).format(date),
        selected: value === this.value,
        current: value === currentValue,
        disabled: this.isOutsideRange(value)
      };
    });
  }

  writeValue(value: string | null): void {
    this.value = value || '';
    const parsed = this.parseValue(this.value);
    if (parsed) this.viewYear = parsed.getFullYear();
  }

  registerOnChange(fn: (value: string) => void): void {
    this.onChange = fn;
  }

  registerOnTouched(fn: () => void): void {
    this.onTouched = fn;
  }

  setDisabledState(disabled: boolean): void {
    this.isDisabled = disabled;
    if (disabled) this.isOpen = false;
  }

  toggle(): void {
    if (this.isDisabled) return;
    this.isOpen = !this.isOpen;
    if (this.isOpen) {
      this.viewYear = this.parseValue(this.value)?.getFullYear() ?? new Date().getFullYear();
    } else {
      this.onTouched();
    }
  }

  moveYear(offset: number): void {
    this.viewYear += offset;
  }

  selectMonth(month: MonthOption): void {
    if (!month.disabled) this.commit(month.value);
  }

  selectCurrentMonth(): void {
    const value = this.toValue(new Date());
    if (!this.isOutsideRange(value)) this.commit(value);
  }

  clearSelection(): void {
    if (this.allowClear) this.commit('');
  }

  isCurrentMonthDisabled(): boolean {
    return this.isOutsideRange(this.toValue(new Date()));
  }

  close(): void {
    if (!this.isOpen) return;
    this.isOpen = false;
    this.onTouched();
  }

  trackMonth(_index: number, month: MonthOption): string {
    return month.value;
  }

  @HostListener('document:click', ['$event'])
  handleDocumentClick(event: MouseEvent): void {
    if (this.isOpen && !this.elementRef.nativeElement.contains(event.target as Node)) this.close();
  }

  @HostListener('keydown.escape')
  handleEscape(): void {
    this.close();
  }

  private commit(value: string): void {
    this.value = value;
    const parsed = this.parseValue(value);
    if (parsed) this.viewYear = parsed.getFullYear();
    this.onChange(value);
    this.onTouched();
    this.isOpen = false;
  }

  private isOutsideRange(value: string): boolean {
    return (!!this.min && value < this.min) || (!!this.max && value > this.max);
  }

  private parseValue(value: string): Date | null {
    const match = /^(\d{4})-(\d{2})$/.exec(value);
    if (!match) return null;
    const month = Number(match[2]);
    if (month < 1 || month > 12) return null;
    return new Date(Number(match[1]), month - 1, 1);
  }

  private toValue(date: Date): string {
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}`;
  }
}

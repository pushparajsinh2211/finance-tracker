import { Component } from '@angular/core';
import { ComponentFixture, TestBed } from '@angular/core/testing';
import { FormsModule } from '@angular/forms';
import { By } from '@angular/platform-browser';
import { MonthPickerComponent } from './month-picker.component';

@Component({
  standalone: true,
  imports: [FormsModule, MonthPickerComponent],
  template: `
    <app-month-picker
      inputId="test-month"
      [(ngModel)]="month"
      [allowClear]="true">
    </app-month-picker>
  `
})
class TestHostComponent {
  month = '2026-03';
}

describe('MonthPickerComponent', () => {
  let fixture: ComponentFixture<TestHostComponent>;
  let host: TestHostComponent;

  beforeEach(async () => {
    await TestBed.configureTestingModule({ imports: [TestHostComponent] }).compileComponents();
    fixture = TestBed.createComponent(TestHostComponent);
    host = fixture.componentInstance;
    fixture.detectChanges();
    await fixture.whenStable();
    fixture.detectChanges();
  });

  it('uses one button for the full visible month control', () => {
    const trigger = fixture.debugElement.query(By.css('#test-month'));

    expect(trigger.nativeElement.tagName).toBe('BUTTON');
    expect(trigger.query(By.css('.trigger-icon'))).toBeTruthy();
    expect(trigger.nativeElement.textContent).toContain('March 2026');

    (trigger.query(By.css('.trigger-icon')).nativeElement as SVGElement).dispatchEvent(
      new MouseEvent('click', { bubbles: true })
    );
    fixture.detectChanges();

    expect(fixture.debugElement.query(By.css('.month-popover'))).toBeTruthy();
  });

  it('propagates a selected month and closes the popover', async () => {
    fixture.debugElement.query(By.css('#test-month')).triggerEventHandler('click');
    fixture.detectChanges();

    const april = fixture.debugElement.queryAll(By.css('.month-option'))[3];
    april.triggerEventHandler('click');
    fixture.detectChanges();
    await fixture.whenStable();

    expect(host.month).toBe('2026-04');
    expect(fixture.debugElement.query(By.css('.month-popover'))).toBeNull();
  });

  it('supports year navigation and clearing the filter', async () => {
    fixture.debugElement.query(By.css('#test-month')).triggerEventHandler('click');
    fixture.detectChanges();

    fixture.debugElement.query(By.css('[aria-label="Next year"]')).triggerEventHandler('click');
    fixture.detectChanges();
    expect(fixture.nativeElement.querySelector('.month-header strong').textContent.trim()).toBe('2027');

    fixture.debugElement.query(By.css('.footer-action.clear')).triggerEventHandler('click');
    fixture.detectChanges();
    await fixture.whenStable();

    expect(host.month).toBe('');
  });

  it('closes on Escape without changing the selected month', () => {
    fixture.debugElement.query(By.css('#test-month')).triggerEventHandler('click');
    fixture.detectChanges();

    fixture.debugElement.query(By.css('#test-month')).nativeElement.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })
    );
    fixture.detectChanges();

    expect(host.month).toBe('2026-03');
    expect(fixture.debugElement.query(By.css('.month-popover'))).toBeNull();
  });
});

import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { RouterModule } from '@angular/router';
import {
  RecurringInsight,
  RecurringInsightService,
  RecurringInsightStatus
} from './recurring-insight.service';

@Component({
  selector: 'app-recurring-insights',
  standalone: true,
  imports: [CommonModule, RouterModule],
  templateUrl: './recurring-insights.component.html',
  styleUrls: ['./recurring-insights.component.css']
})
export class RecurringInsightsComponent implements OnInit {
  insights: RecurringInsight[] = [];
  status: RecurringInsightStatus = 'active';
  loading = true;
  error = '';
  success = '';
  disclaimer = '';
  private loadRequestId = 0;

  constructor(private readonly insightService: RecurringInsightService) {}

  ngOnInit(): void {
    this.load();
  }

  load(): void {
    const requestedStatus = this.status;
    const requestId = ++this.loadRequestId;
    this.loading = true;
    this.error = '';
    this.insightService.list(requestedStatus).subscribe({
      next: result => {
        if (requestId !== this.loadRequestId || requestedStatus !== this.status) return;
        this.insights = result.items;
        this.disclaimer = result.disclaimer;
        this.loading = false;
      },
      error: error => {
        if (requestId !== this.loadRequestId || requestedStatus !== this.status) return;
        this.error = error.error?.message ?? 'Recurring-payment insights could not be loaded.';
        this.loading = false;
      }
    });
  }

  selectStatus(status: RecurringInsightStatus): void {
    this.status = status;
    this.success = '';
    this.load();
  }

  updateStatus(insight: RecurringInsight, status: RecurringInsightStatus): void {
    insight.saving = true;
    this.error = '';
    this.success = '';
    this.insightService.setStatus(insight.merchantKey, status).subscribe({
      next: () => {
        insight.saving = false;
        this.success = status === 'dismissed'
          ? insight.merchantName + ' was hidden from active insights.'
          : insight.merchantName + ' was restored.';
        this.load();
      },
      error: error => {
        insight.saving = false;
        this.error = error.error?.message ?? 'The insight preference could not be saved.';
      }
    });
  }

  confidence(value: number): string {
    return Math.round(Number(value) * 100) + '% pattern confidence';
  }

  cadenceLabel(cadence: RecurringInsight['cadence']): string {
    return cadence.charAt(0).toUpperCase() + cadence.slice(1);
  }
}

import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { RouterModule } from '@angular/router';
import {
  AnomalyInsight,
  AnomalyInsightService,
  AnomalyInsightStatus
} from './anomaly-insight.service';

@Component({
  selector: 'app-anomaly-insights',
  standalone: true,
  imports: [CommonModule, RouterModule],
  templateUrl: './anomaly-insights.component.html',
  styleUrls: ['./anomaly-insights.component.css']
})
export class AnomalyInsightsComponent implements OnInit {
  insights: AnomalyInsight[] = [];
  status: AnomalyInsightStatus = 'active';
  loading = true;
  error = '';
  success = '';
  disclaimer = '';
  private loadRequestId = 0;

  constructor(private readonly insightService: AnomalyInsightService) {}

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
        this.error = error.error?.message ?? 'Unusual-amount insights could not be loaded.';
        this.loading = false;
      }
    });
  }

  selectStatus(status: AnomalyInsightStatus): void {
    this.status = status;
    this.success = '';
    this.load();
  }

  updateStatus(insight: AnomalyInsight, status: AnomalyInsightStatus): void {
    insight.saving = true;
    this.error = '';
    this.success = '';
    this.insightService.setStatus(insight.transactionId, status).subscribe({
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
    return Math.round(Number(value) * 100) + '% threshold confidence';
  }
}

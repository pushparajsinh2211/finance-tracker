import { Injectable } from '@angular/core';
import { HttpClient, HttpParams } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';

export type AnomalyInsightStatus = 'active' | 'dismissed';

export interface AnomalyInsight {
  transactionId: string;
  merchantKey: string;
  merchantName: string;
  occurredAt: string;
  amount: number;
  currency: string;
  baselineCount: number;
  typicalAmount: number;
  thresholdAmount: number;
  multipleOfTypical: number;
  confidence: number;
  status: AnomalyInsightStatus;
  explanation: string;
  saving?: boolean;
}

export interface AnomalyInsightPage {
  items: AnomalyInsight[];
  generatedAt: string;
  method: string;
  disclaimer: string;
}

@Injectable({ providedIn: 'root' })
export class AnomalyInsightService {
  private readonly apiUrl = environment.apiUrl + '/api/financehub/insights/anomalies';

  constructor(private readonly http: HttpClient) {}

  list(status: AnomalyInsightStatus): Observable<AnomalyInsightPage> {
    return this.http.get<AnomalyInsightPage>(
      this.apiUrl,
      { params: new HttpParams().set('status', status) }
    );
  }

  setStatus(
    transactionId: string,
    status: AnomalyInsightStatus
  ): Observable<{ transactionId: string; status: AnomalyInsightStatus }> {
    return this.http.post<{ transactionId: string; status: AnomalyInsightStatus }>(
      this.apiUrl + '/status',
      { transactionId, status }
    );
  }
}

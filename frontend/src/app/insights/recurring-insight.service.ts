import { Injectable } from '@angular/core';
import { HttpClient, HttpParams } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';

export type RecurringInsightStatus = 'active' | 'dismissed';

export interface RecurringInsight {
  merchantKey: string;
  merchantName: string;
  cadence: 'weekly' | 'monthly' | 'quarterly' | 'annual';
  occurrenceCount: number;
  averageAmount: number;
  monthlyEquivalent: number;
  annualEstimate: number;
  firstSeen: string;
  lastSeen: string;
  nextExpected: string;
  confidence: number;
  status: RecurringInsightStatus;
  explanation: string;
  saving?: boolean;
}

export interface RecurringInsightPage {
  items: RecurringInsight[];
  generatedAt: string;
  method: string;
  disclaimer: string;
}

@Injectable({ providedIn: 'root' })
export class RecurringInsightService {
  private readonly apiUrl = environment.apiUrl + '/api/financehub/insights/recurring';

  constructor(private readonly http: HttpClient) {}

  list(status: RecurringInsightStatus): Observable<RecurringInsightPage> {
    return this.http.get<RecurringInsightPage>(
      this.apiUrl,
      { params: new HttpParams().set('status', status) }
    );
  }

  setStatus(
    merchantKey: string,
    status: RecurringInsightStatus
  ): Observable<{ merchantKey: string; status: RecurringInsightStatus }> {
    return this.http.post<{ merchantKey: string; status: RecurringInsightStatus }>(
      this.apiUrl + '/status',
      { merchantKey, status }
    );
  }
}

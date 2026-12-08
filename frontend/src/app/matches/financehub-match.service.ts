import { Injectable } from '@angular/core';
import { HttpClient, HttpParams } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';

export type MatchStatus = 'suggested' | 'confirmed' | 'rejected' | 'all';
export type MatchType = 'transfer' | 'card_payment';

export interface MatchedTransaction {
  id: string;
  occurredAt: string;
  description: string;
  amount: number;
  currency: string;
  direction: 'debit' | 'credit';
  accountId: string;
  accountName: string;
  sourceType: string;
  maskedIdentifier?: string;
}

export interface FinanceHubMatch {
  id: string;
  matchType: MatchType;
  score: number;
  reasons: string[];
  status: 'suggested' | 'confirmed' | 'rejected';
  reviewedAt?: string;
  createdAt: string;
  transaction: MatchedTransaction;
  candidate: MatchedTransaction;
  saving?: boolean;
}

export interface MatchPage {
  items: FinanceHubMatch[];
  page: number;
  pageSize: number;
  totalCount: number;
  totalPages: number;
  suggestedCount: number;
  confirmedCount: number;
  rejectedCount: number;
}

@Injectable({ providedIn: 'root' })
export class FinanceHubMatchService {
  private readonly apiUrl = environment.apiUrl + '/api/financehub/matches';

  constructor(private readonly http: HttpClient) {}

  list(status: MatchStatus, page = 1, pageSize = 20): Observable<MatchPage> {
    const params = new HttpParams()
      .set('status', status)
      .set('page', page)
      .set('pageSize', pageSize);
    return this.http.get<MatchPage>(this.apiUrl, { params });
  }

  refresh(): Observable<{ createdCount: number }> {
    return this.http.post<{ createdCount: number }>(this.apiUrl + '/refresh', {});
  }

  review(
    id: string,
    decision: 'confirmed' | 'rejected'
  ): Observable<{ id: string; status: string; matchType: MatchType; conflictsRejected: number }> {
    return this.http.post<{ id: string; status: string; matchType: MatchType; conflictsRejected: number }>(
      this.apiUrl + '/' + id + '/review',
      { decision }
    );
  }
}

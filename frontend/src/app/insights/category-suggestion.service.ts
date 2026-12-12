import { Injectable } from '@angular/core';
import { HttpClient, HttpParams } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';

export type CategorySuggestionStatus = 'active' | 'dismissed';

export interface CategorySuggestion {
  transactionId: string;
  merchantName: string;
  occurredAt: string;
  amount: number;
  currency: string;
  categoryId: string;
  categoryName: string;
  categoryColor?: string;
  evidenceCount: number;
  totalEvidenceCount: number;
  confidence: number;
  status: CategorySuggestionStatus;
  explanation: string;
  saving?: boolean;
}

export interface CategorySuggestionPage {
  items: CategorySuggestion[];
  generatedAt: string;
  method: string;
  disclaimer: string;
}

@Injectable({ providedIn: 'root' })
export class CategorySuggestionService {
  private readonly apiUrl = environment.apiUrl + '/api/financehub/insights/categories';

  constructor(private readonly http: HttpClient) {}

  list(status: CategorySuggestionStatus): Observable<CategorySuggestionPage> {
    return this.http.get<CategorySuggestionPage>(this.apiUrl, {
      params: new HttpParams().set('status', status)
    });
  }

  setStatus(transactionId: string, status: CategorySuggestionStatus): Observable<unknown> {
    return this.http.post(this.apiUrl + '/status', { transactionId, status });
  }

  accept(transactionId: string, categoryId: string): Observable<unknown> {
    return this.http.post(this.apiUrl + '/accept', { transactionId, categoryId });
  }
}

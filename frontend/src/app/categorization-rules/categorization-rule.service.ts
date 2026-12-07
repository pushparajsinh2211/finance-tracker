import { Injectable } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';

export type RuleField = 'merchant' | 'narration' | 'upi_handle' | 'amount' | 'account';
export type RuleOperator = 'contains' | 'equals';

export interface CategorizationRuleMatch {
  field: RuleField;
  operator: RuleOperator;
  value: string;
}

export interface CategorizationRule {
  id: string;
  name: string;
  priority: number;
  enabled: boolean;
  match: CategorizationRuleMatch;
  categoryId: string;
  categoryName: string;
  categoryColor: string;
  matchedCount: number;
  appliedCount: number;
  createdAt: string;
  updatedAt: string;
  saving?: boolean;
}

export interface RuleAccountOption {
  id: string;
  name: string;
  sourceType: string;
  maskedIdentifier?: string;
}

export interface CategorizationRulePage {
  items: CategorizationRule[];
  accounts: RuleAccountOption[];
}

export interface RulePreviewItem {
  id: string;
  occurredAt: string;
  description: string;
  accountName: string;
  amount: number;
  currency: string;
  direction: 'debit' | 'credit';
  currentCategoryName?: string;
  willUpdate: boolean;
}

export interface RulePreview {
  totalCount: number;
  eligibleCount: number;
  items: RulePreviewItem[];
}

export interface RuleApplication {
  matchedCount: number;
  updatedCount: number;
  skippedUserCount: number;
}

@Injectable({ providedIn: 'root' })
export class CategorizationRuleService {
  private readonly apiUrl = environment.apiUrl + '/api/financehub/categorization-rules';

  constructor(private readonly http: HttpClient) {}

  list(): Observable<CategorizationRulePage> {
    return this.http.get<CategorizationRulePage>(this.apiUrl);
  }

  preview(match: CategorizationRuleMatch): Observable<RulePreview> {
    return this.http.post<RulePreview>(this.apiUrl + '/preview', { match });
  }

  create(
    name: string,
    match: CategorizationRuleMatch,
    categoryId: string,
    applyExisting: boolean
  ): Observable<CategorizationRule & { application: RuleApplication }> {
    return this.http.post<CategorizationRule & { application: RuleApplication }>(
      this.apiUrl,
      { name, match, categoryId, applyExisting }
    );
  }

  setEnabled(id: string, enabled: boolean): Observable<{ id: string; enabled: boolean }> {
    return this.http.patch<{ id: string; enabled: boolean }>(
      this.apiUrl + '/' + id + '/enabled',
      { enabled }
    );
  }

  apply(id: string): Observable<RuleApplication> {
    return this.http.post<RuleApplication>(this.apiUrl + '/' + id + '/apply', {});
  }

  delete(id: string): Observable<{ id: string; deleted: boolean }> {
    return this.http.delete<{ id: string; deleted: boolean }>(this.apiUrl + '/' + id);
  }
}

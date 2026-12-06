import { Injectable } from '@angular/core';
import { HttpClient, HttpParams } from '@angular/common/http';
import { Observable } from 'rxjs';
import { environment } from '../../environments/environment';
import { AuthService } from '../auth/auth.service';

export interface UnifiedLedgerEntry {
  id: string;
  source: 'manual' | 'imported';
  expenseId?: string;
  transactionId?: string;
  date: string;
  amount: number;
  signedAmount: number;
  direction: 'debit' | 'credit';
  transactionType: string;
  description: string;
  note: string;
  categoryId?: string;
  categoryName?: string;
  categoryColor?: string;
  needsReview: boolean;
  isRecurring: boolean;
  receiptUrl?: string;
  accountName?: string;
}

export interface UnifiedLedgerResponse {
  items: UnifiedLedgerEntry[];
  totalCount: number;
  manualCount: number;
  importedCount: number;
  reviewCount: number;
  totalSpent: number;
  averageExpense: number;
  topCategoryId?: string;
  limited: boolean;
}

export interface UnifiedLedgerFilters {
  startDate?: string;
  endDate?: string;
  categoryId?: string;
}

@Injectable({
  providedIn: 'root'
})
export class ExpenseService {
  private apiUrl = environment.apiUrl + '/api/expenses';
  private ledgerUrl = environment.apiUrl + '/api/financehub/ledger';

  constructor(private http: HttpClient, private authService: AuthService) { }



  getUnifiedLedger(filters?: UnifiedLedgerFilters): Observable<UnifiedLedgerResponse> {
    let params = new HttpParams();
    if (filters?.startDate) params = params.set('startDate', filters.startDate);
    if (filters?.endDate) params = params.set('endDate', filters.endDate);
    if (filters?.categoryId) params = params.set('categoryId', filters.categoryId);
    return this.http.get<UnifiedLedgerResponse>(this.ledgerUrl, { params });
  }

  getExpenses(filters?: any): Observable<any[]> {
    let params: any = {};
    if (filters?.startDate) params.startDate = filters.startDate;
    if (filters?.endDate) params.endDate = filters.endDate;
    if (filters?.categoryId) params.categoryId = filters.categoryId;
    return this.http.get<any[]>(this.apiUrl, { params });
  }

  addExpense(expense: any): Observable<any> {
    return this.http.post(this.apiUrl, expense);
  }

  updateExpense(id: string, expense: any): Observable<any> {
    return this.http.patch(`${this.apiUrl}/${id}`, expense);
  }

  deleteExpense(id: string): Observable<any> {
    return this.http.delete(`${this.apiUrl}/${id}`);
  }
}
